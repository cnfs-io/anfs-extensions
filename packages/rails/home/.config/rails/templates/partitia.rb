# frozen_string_literal: true

# partitia.rb: wire an app with the engines its recipe selects (ROADMAP D5, D6.5).
#
# The recipe is the answers file (`cnfs new single <name>`: recipes/single.yml):
#
#   templates:
#     partitia:
#       engines: [support, dev, iam, signin]   # + tenanted for multi
#       telemetry: false                         # optional: no partitia:support:telemetry
#       tenancy: multi                                     # optional: single or multi
#       tenants: [acme]                                    # demo tenants (with tenanted)
#       layout: erb                                        # with ui: phlex (default) or erb
#       seeds: chat-seeds.rb                               # demo data: a Ruby file beside the recipe
#
# The recipe names the engines asked for, by short name (iam, okf) or gem name (appwork-okf);
# partitia's and appwork's alike. The engine catalog (catalog.rb beside these templates: each
# linked engine's gemspec metadata, partitia.requires, .tenancy, .install_after...) adds what
# they require, checks tenancy, and orders the installers (tenanted first: support installs after
# it). Each engine is added to the Gemfile by gem name, from the gem server (cnfs gems: a
# `source "<CNFS_GEMS_URL>/private"` block, the lockfile free of local paths), with
# CNFS_GEM_SOURCE=git from their release tags in their public repositories (a lockfile anyone can
# bundle), or with CNFS_GEM_SOURCE=local from gem-local's checkouts ($RUBY_LOCAL_GEMS_HOME,
# `gem-local list`), with the unreleased gems an engine needs (partitia-anfs's anfs-sdk and
# anfs-model), then bundled; the installers run in that order, then db:prepare, then (with tenanted) db:seed provisions the platform database and the demo
# tenants. The app keeps its recipe in cnfs/recipe.yml, so
# `cnfs template apply partitia` in it does the same again; the installers are idempotent, so a
# second run changes nothing. With iam and signin it adds /me, the page a sign-in is checked on
# (D6), and ends with how the first sign-in goes (root's bootstrap link token). With ui (partitia-ui,
# D9) it adds the app's Tailwind (tailwindcss-rails) before the installers, then writes the app's
# layout on partitia-ui's shell (a Phlex layout; `layout: erb` keeps Rails' ERB layout and renders
# the shell in its body), wires the shell's seams to iam and signin, makes /me a Phlex view, and
# (with tenanted) opens the tenant console in development to this machine. With iam, the app's
# ApplicationController resolves the signed-in principal on every request (the shell's user menu
# and engines' screens read it); with appwork-chatter too, chatter's seams are wired to it. A
# recipe's `seeds:` file is copied to cnfs/seeds/ and loaded by db/seeds.rb, and db:seed runs.
# The app is RuboCop clean as generated: RubyUI's vendored components are excluded in its
# .rubocop.yml, and what the installers leave out of omakase's style is put right.

# Guard check if this template was invoked by the main template or on CLI with -m
unless defined?(tpl)
  require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/lib")
  validate_context
end

require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/catalog").to_s

set_template(__FILE__, self)
tpl.accepts(:engines, :telemetry, :tenancy, :tenants, :layout, :seeds)

# telemetry (partitia-telemetry) is partitia-support's now (support D7): a recipe or an app's
# cnfs/recipe.yml that still names it asks for support, whose telemetry installer runs anyway
RETIRED_ENGINES = %w[telemetry partitia-telemetry].freeze

# The engines the recipe asks for, as it names them
def partitia_engines
  @partitia_engines ||= Array(tpl.config[:engines]).map { |e| RETIRED_ENGINES.include?(e.to_s) ? "support" : e.to_s }.uniq
end

# Telemetry (partitia:support:telemetry: the OTel SDK, the OTLP exporter, the instrumentation and
# Sentry/GlitchTip) is installed with support unless the recipe says `telemetry: false`
def partitia_telemetry? = partitia_telemetry_wanted && partitia_has?("support")

def partitia_telemetry_wanted
  @partitia_telemetry_wanted = tpl.config[:telemetry] != false unless defined?(@partitia_telemetry_wanted)
  @partitia_telemetry_wanted
end

# single or multi when the recipe says; else the catalog infers it (multi with tenanted)
def partitia_tenancy
  @partitia_tenancy ||= tpl.config[:tenancy]&.to_s
end

# The catalog's answer: the engines (asked first, then what they require), the install order, the
# tenancy. Fails the template with the catalog's reason.
def partitia_resolution
  @partitia_resolution ||= CnfsCatalog.load(partitia_gems_home).resolve(partitia_engines, tenancy: partitia_tenancy)
rescue CnfsCatalog::Error => e
  raise Thor::Error, "partitia: #{e.message}"
end

# Whether the app has an engine (short or gem name), asked for or required
def partitia_has?(*names) = names.all? { |n| partitia_resolution.include?(n) }

def partitia_tenants
  @partitia_tenants ||= Array(tpl.config[:tenants]).map(&:to_s)
end

def partitia_gems_home
  ENV.fetch("RUBY_LOCAL_GEMS_HOME") do
    File.join(ENV.fetch("XDG_DATA_HOME") { File.join(Dir.home, ".local/share") }, "gems")
  end
end

def partitia_gem_in_gemfile?(name)
  File.read(File.join(destination_root, "Gemfile")).match?(/^\s*gem\s+["']#{Regexp.escape(name)}["']/)
end

# Where the engines come from (cnfs's CNFS_GEM_SOURCE): gemstash, the gem server's private
# source (the default: released gems, a lockfile that needs that server); git, the release tag in
# each engine's public repository (a lockfile anyone can bundle: what a promoted app needs); or
# local, gem-local's checkouts (working on the gems themselves). Each has a branch in
# partitia_gem_line and in partitia_gem_blocks, and is named in cnfs's cmd_new
PARTITIA_GEM_SOURCES = %w[gemstash git local].freeze

def partitia_gem_source
  source = ENV.fetch("CNFS_GEM_SOURCE", "").strip
  source = "gemstash" if source.empty?
  raise Thor::Error, "partitia: CNFS_GEM_SOURCE is gemstash, git or local, not #{source}" unless PARTITIA_GEM_SOURCES.include?(source)

  source
end

def partitia_gems_source_url
  "#{ENV.fetch('CNFS_GEMS_URL', '').strip.then { |u| u.empty? ? 'http://localhost:9292' : u }.chomp('/')}/private"
end

# One engine's Gemfile line: from the gem server, the release series of the catalog's checkout
# (the gems are released in lockstep); from Git, its name (the block's tag is the version); from a
# checkout, its gem-local link, read when bundler runs so no path into anyone's home is written
# into the Gemfile
def partitia_gem_line(engine)
  case partitia_gem_source
  when "local" then %(gem "#{engine.name}", path: "\#{partitia_gems}/#{engine.name}")
  when "git" then %(gem "#{engine.name}")
  else
    series = Gem::Version.new(engine.version).segments.first(2).join(".")
    %(gem "#{engine.name}", "~> #{series}.0")
  end
end

# The engines' lines, each in its Bundler groups (partitia.groups; dev's: development test)
def partitia_gem_lines(engines)
  engines.map do |engine|
    line = partitia_gem_line(engine)
    engine.groups.any? ? "group #{engine.groups.map { |g| ":#{g}" }.join(', ')} do\n  #{line}\nend" : line
  end.join("\n")
end

# An engine's repository and release tag: cnfs release tags a repository's gems in lockstep,
# v<VERSION>, and VERSION stays at the last release until the next. Refused, before anything is
# written, when nobody else could bundle it: no public repository, or it needs a gem at an
# unreleased version (partitia-anfs's anfs-sdk), which its own release tag does not bring
def partitia_git_release(engine)
  raise Thor::Error, "partitia: #{engine.name}'s gemspec names no https repository (source_code_uri): CNFS_GEM_SOURCE=git cannot fetch it" unless engine.repository

  if engine.unreleased.any?
    raise Thor::Error, "partitia: #{engine.name} needs unreleased gems (#{engine.unreleased.map { |d| "#{d.name} #{d.requirement}" }.join(', ')}): " \
                       "CNFS_GEM_SOURCE=git takes releases only; use CNFS_GEM_SOURCE=local, or leave #{engine.name} out"
  end

  [engine.repository, "v#{engine.version}"]
end

# With gem-local's checkouts, the unreleased gems the engines need, linked there too (partitia-anfs's
# anfs-sdk and anfs-model); one not linked stops the template before anything is written
def partitia_unreleased_gems
  return [] unless partitia_gem_source == "local"

  CnfsCatalog.unreleased_gems(partitia_resolution.engines, partitia_gems_home)
rescue CnfsCatalog::Error => e
  raise Thor::Error, "partitia: #{e.message}"
end

# What goes into the Gemfile for engines: a comment, then a block per source
def partitia_gem_blocks(engines)
  indented = ->(list) { partitia_gem_lines(list).gsub(/^/, "  ") }
  case partitia_gem_source
  when "local"
    # Once: a later apply adds its lines below
    home = <<~RUBY unless File.read(File.join(destination_root, "Gemfile")).include?("partitia_gems =")

      # Partitia's and appwork's engines, by gem name from gem-local's links (gem-local list;
      # CNFS_GEM_SOURCE=local)
      partitia_gems = ENV.fetch("RUBY_LOCAL_GEMS_HOME") { File.join(ENV.fetch("XDG_DATA_HOME") { File.join(Dir.home, ".local/share") }, "gems") }
    RUBY
    "#{home}#{partitia_gem_lines(engines)}\n"
  when "git"
    blocks = engines.group_by { |e| partitia_git_release(e) }.map do |(repository, tag), list|
      %(git "#{repository}", tag: "#{tag}" do\n#{indented.call(list)}\nend\n)
    end
    "\n# Partitia's and appwork's engines, from their release tags (another release: change the tag,\n" \
      "# then bundle install)\n#{blocks.join}"
  else
    <<~RUBY

      # Partitia's and appwork's engines, from the gem server's private source (cnfs gems;
      # cnfs new with CNFS_GEM_SOURCE=git names their release tags instead, local gem-local's checkouts)
      source "#{partitia_gems_source_url}" do
      #{indented.call(engines)}
      end
    RUBY
  end
end

def partitia_add_gems
  engines = partitia_resolution.engines + partitia_unreleased_gems
  missing = engines.reject { |e| partitia_gem_in_gemfile?(e.name) }
  return say_status(:identical, "Gemfile (#{engines.join(', ')})", :blue) if missing.empty?

  append_to_file "Gemfile", partitia_gem_blocks(missing)
end

# The app's own copy of its recipe, cnfs/recipe.yml (written once): what cnfs regen and a later
# apply read
def partitia_record_recipe
  return if File.exist?(File.join(destination_root, "cnfs/recipe.yml"))

  create_file "cnfs/recipe.yml", recipe_file ? partitia_recipe_text(recipe_file) : partitia_recipe_dump
end

# The recipe as written, but for what is the app's: recipe: (where it came from), its seeds file's
# place, and services:, which cnfs new puts in cnfs/cnfs.yml
def partitia_recipe_text(file)
  text = file.read.delete_prefix("---\n")
  text = "#{text.chomp}\n".gsub(/(?:^#.*\n)*^services:.*\n(?:^[ \t]*-.*\n)*/, "")
  text = text.sub(/\A((?:#.*\n|\s*\n)*)/) { "#{$1}recipe: #{file.basename('.yml')}\n" } unless text.match?(/^recipe:/)
  text = text.sub(/^(\s+seeds:)[^#\n]*/) { "#{$1} seeds/#{File.basename(partitia_seeds)}" } if partitia_seeds
  "---\n#{text}"
end

# No recipe file: the answers the engines were chosen by
def partitia_recipe_dump
  section = { "engines" => partitia_engines }
  section["tenancy"] = partitia_tenancy if partitia_tenancy
  section["tenants"] = partitia_tenants unless partitia_tenants.empty?
  section["layout"] = partitia_layout_kind if tpl.config[:layout]
  section["telemetry"] = false unless partitia_telemetry_wanted
  YAML.dump("templates" => { "partitia" => section })
end

# Secrets that must never be committed, ignored from the start so the app stays clean:
# - config/partitia_<engine>.local.yml: what cnfs services stores (CNFS_SECRETS_STORE=local)
# - config/credentials/*.key: per-environment credential keys (Rails ignores only /config/*.key)
PARTITIA_IGNORED_SECRETS = {
  "/config/*.local.yml" => "Secrets cnfs services stores (CNFS_SECRETS_STORE=local)",
  "/config/credentials/*.key" => "Per-environment credential keys"
}.freeze

def partitia_ignore_local_secrets
  gitignore = File.join(destination_root, ".gitignore")
  PARTITIA_IGNORED_SECRETS.each do |line, comment|
    next if File.exist?(gitignore) && File.read(gitignore).lines.map(&:chomp).include?(line)

    append_to_file ".gitignore", "\n# #{comment}\n#{line}\n"
  end
end

# Seeds the platform database and the demo tenants (idempotent: db:seed runs on every apply)
def partitia_seed_tenants
  marker = "# partitia: the platform database and the demo tenants"
  seeds = File.join(destination_root, "db/seeds.rb")
  return if File.exist?(seeds) && File.read(seeds).include?(marker)

  append_to_file "db/seeds.rb", <<~RUBY

    #{marker} (the recipe's; http://<subdomain>.localhost:3000)
    Partitia::Tenanted.provision_platform!(owner_email: "owner@example.test")
    [ #{partitia_tenants.map(&:inspect).join(", ")} ].each do |subdomain|
      Partitia::Tenanted::Tenant.find_or_create_by!(subdomain: subdomain) do |tenant|
        tenant.name = subdomain.capitalize
        tenant.owner_email = "owner@\#{subdomain}.test"
      end
    end
  RUBY
end

PARTITIA_RUBOCOP_MARKER = "# cnfs new: RubyUI's components are vendored"

# RuboCop clean as generated (the app's rubocop-rails-omakase): RubyUI's components
# (app/components/ruby_ui, ruby_ui:component's copies, kept as generated so a regeneration diffs
# cleanly) are excluded in .rubocop.yml, and the blank line partitia:tenanted:install leaves at
# the top of development.rb's configure block goes
def partitia_rubocop
  rubocop = File.join(destination_root, ".rubocop.yml")
  if File.directory?(File.join(destination_root, "app/components/ruby_ui")) && File.exist?(rubocop) &&
     !File.read(rubocop).include?(PARTITIA_RUBOCOP_MARKER)
    append_to_file ".rubocop.yml", <<~YAML

      #{PARTITIA_RUBOCOP_MARKER} (ruby_ui:component's copies, not omakase-clean); leave them as
      # generated
      inherit_mode:
        merge:
          - Exclude
      AllCops:
        Exclude:
          - "app/components/ruby_ui/**/*"
    YAML
  end
  development = File.join(destination_root, "config/environments/development.rb")
  return unless File.exist?(development) && File.read(development).match?(/configure do\n\n/)

  gsub_file "config/environments/development.rb", /(Rails\.application\.configure do\n)\n+/, "\\1"
end

# The recipe's demo data (templates.partitia.seeds: a Ruby file beside the recipe), as the app's
# cnfs/seeds/<file>, loaded by db/seeds.rb. Written once (the app's afterwards: a later apply keeps
# it); it must be idempotent, since db:seed runs on every apply.
def partitia_seeds
  return @partitia_seeds if defined?(@partitia_seeds)

  @partitia_seeds = tpl.config[:seeds]&.to_s
end

PARTITIA_SEEDS_MARKER = "# partitia: the recipe's demo data"

def partitia_seed_recipe
  return unless partitia_seeds

  name = File.basename(partitia_seeds)
  rel = "cnfs/seeds/#{name}"
  if File.exist?(File.join(destination_root, rel))
    say_status :identical, "#{rel} (kept: the app's)", :blue
  else
    source = [recipe_file&.dirname, init_path].compact.map { |dir| dir.join(partitia_seeds) }.find(&:exist?)
    return say_status(:missing, "seeds: #{partitia_seeds} is not beside the recipe", :yellow) unless source

    create_file rel, source.read
  end
  seeds = File.join(destination_root, "db/seeds.rb")
  line = %(load Rails.root.join("#{rel}").to_s)
  return if File.exist?(seeds) && File.read(seeds).include?(line)

  append_to_file "db/seeds.rb", "\n#{PARTITIA_SEEDS_MARKER} (#{rel}; idempotent)\n#{line}\n"
end

# db:seed when this template put something in db/seeds.rb (the platform database and demo
# tenants, the recipe's demo data)
def partitia_seeded?
  seeds = File.join(destination_root, "db/seeds.rb")
  File.exist?(seeds) && File.read(seeds).match?(/^# partitia: /)
end

# The page a sign-in is checked on (ROADMAP D6): /me requires sign-in (to the IdP when signed
# out) and shows who is signed in, from which database. signin lands there after sign-in, after
# a failed one (after_failure_path, the reason in the flash) and after signing out (its notice).
# With partitia-ui (D9) it is a Phlex view in the shell (the layout renders the flash); without,
# tiny ERB. App-owned: written once, and replaced later only while it is still a version this
# template wrote (PARTITIA_ME_STOCK), so a second apply changes nothing and an app's own edits
# are kept.
PARTITIA_ME_CONTROLLER = <<~RUBY
  # Who is signed in (cnfs new, ROADMAP D6): the page to check a sign-in on. The app's UI is
  # partitia-ui's (D9).
  class MeController < ApplicationController
    include Partitia::Iam::Authenticatable

    def show
      # A failed sign-in lands here with its reason (signin's after_failure_path): show it
      return redirect_to(partitia_signin.login_path) unless current_user || flash[:alert]

      # The database the principal was read from: the tenant's, with partitia-tenanted
      @database = Partitia::Iam::Principal.connection_db_config.database if current_user
    end
  end
RUBY

PARTITIA_ME_VIEW = <<~ERB
  <%# Tiny on purpose: the app's UI is partitia-ui's (D9) %>
  <% if flash[:alert] %><p id="alert"><%= flash[:alert] %></p><% end %>
  <% if flash[:notice] %><p id="notice"><%= flash[:notice] %></p><% end %>
  <% if current_user %>
    <h1>Signed in</h1>
    <dl>
      <dt>Name</dt><dd id="name"><%= current_user.name %></dd>
      <dt>Email</dt><dd id="email"><%= current_user.email %></dd>
      <dt>Principal</dt><dd id="principal"><%= current_user.to_urn %><%= " (root)" if current_user.root? %></dd>
      <dt>Database</dt><dd id="database"><%= @database %></dd>
    </dl>
    <%= button_to "Sign out", partitia_signin.logout_path, method: :delete %>
  <% else %>
    <h1>Not signed in</h1>
    <p><%= link_to "Sign in", partitia_signin.login_path %></p>
  <% end %>
ERB

# With partitia-ui: the same page as a Phlex view, rendered in the app's layout (the shell)
PARTITIA_ME_CONTROLLER_PHLEX = <<~RUBY
  # Who is signed in (cnfs new, ROADMAP D6): the page to check a sign-in on, in partitia-ui's
  # shell. Signed in: the principal, its URN and the database it was read from. Not signed in:
  # after a failed sign-in (signin's after_failure_path, the reason in flash[:alert]) or after
  # signing out (signin's flash[:notice]); anyone else is sent to sign in.
  class MeController < ApplicationController
    include Partitia::Iam::Authenticatable

    def show
      return redirect_to(partitia_signin.login_path) unless current_user || flash[:alert] || flash[:notice]

      # The database the principal was read from: the tenant's, with partitia-tenanted
      database = Partitia::Iam::Principal.connection_db_config.database if current_user
      render Views::Me::Show.new(user: current_user, database: database, signed_out: flash[:notice].present?)
    end
  end
RUBY

PARTITIA_ME_VIEW_PHLEX = <<~RUBY
  # /me (cnfs new): who is signed in. It renders in the app's layout, partitia-ui's shell, which
  # shows the flash (a failed sign-in's reason as #alert, the sign-out notice as #notice).
  # Signing out is the shell's (the user menu). cnfs smoke --login reads #principal and
  # #database. The app's: edit freely.
  class Views::Me::Show < Views::Base
    def initialize(user:, database: nil, signed_out: false)
      @user = user
      @database = database
      @signed_out = signed_out
    end

    def view_template
      @user ? signed_in : not_signed_in
    end

    private

    def signed_in
      Card(class: "max-w-2xl") do
        CardHeader do
          CardTitle { "Signed in" }
          CardDescription { "The principal this session resolved to, and the database it was read from." }
        end
        CardContent do
          dl(class: "grid grid-cols-1 gap-x-6 gap-y-3 text-sm sm:grid-cols-[7rem_1fr]") do
            field("Name", "name") { @user.name }
            field("Email", "email") { @user.email }
            field("Principal", "principal") { "\#{@user.to_urn}\#{" (root)" if @user.root?}" }
            field("Database", "database") { @database }
          end
        end
      end
    end

    def not_signed_in
      Card(class: "max-w-md") do
        CardHeader do
          CardTitle { @signed_out ? "Signed out" : "Not signed in" }
          CardDescription do
            @signed_out ? "This session is closed. The identity provider may still remember you." : "Sign in to see who you are here."
          end
        end
        CardFooter do
          Link(href: partitia_signin.login_path, variant: :primary, data: { turbo: "false" }) { "Sign in" }
        end
      end
    end

    def field(label, id, &value)
      dt(class: "font-medium text-muted-foreground") { label }
      dd(id: id, class: "break-all font-mono text-xs leading-5", &value)
    end
  end
RUBY

# What earlier versions of this template wrote, which it may replace
PARTITIA_ME_STOCK = {
  "app/controllers/me_controller.rb" => [<<~RUBY, PARTITIA_ME_CONTROLLER],
    # Who is signed in (cnfs new, ROADMAP D6): the page to check a sign-in on. The app's UI is D7's.
    class MeController < ApplicationController
      include Partitia::Iam::Authenticatable

      def show
        return redirect_to(partitia_signin.login_path) unless current_user

        # The database the principal was read from: the tenant's, with partitia-tenanted
        @database = Partitia::Iam::Principal.connection_db_config.database
      end
    end
  RUBY
  "app/views/me/show.html.erb" => [<<~ERB, PARTITIA_ME_VIEW]
    <h1>Signed in</h1>
    <dl>
      <dt>Name</dt><dd id="name"><%= current_user.name %></dd>
      <dt>Email</dt><dd id="email"><%= current_user.email %></dd>
      <dt>Principal</dt><dd id="principal"><%= current_user.to_urn %><%= " (root)" if current_user.root? %></dd>
      <dt>Database</dt><dd id="database"><%= @database %></dd>
    </dl>
    <%= button_to "Sign out", partitia_signin.logout_path, method: :delete %>
  ERB
}.freeze

# Whether a file is absent or still one this template wrote (so it may write its current version)
def partitia_stock?(rel)
  path = File.join(destination_root, rel)
  !File.exist?(path) || PARTITIA_ME_STOCK.fetch(rel, []).include?(File.read(path))
end

# Write an app-owned file once; replace it only while it is what an earlier version wrote
def partitia_app_file(rel, content)
  path = File.join(destination_root, rel)
  return create_file(rel, content) unless File.exist?(path)

  current = File.read(path)
  return if current == content

  if PARTITIA_ME_STOCK.fetch(rel, []).include?(current)
    create_file rel, content, force: true # §5: stock file only (an earlier version of this template's)
  else
    say_status :keep, "#{rel} (yours: edited since cnfs wrote it)", :yellow
  end
end

def partitia_me_page
  return unless partitia_has?("iam", "signin")

  # Phlex when the app has partitia-ui and its /me is still ours (or Phlex already); an app that
  # made the ERB page its own keeps it
  if partitia_has?("ui") && partitia_stock?("app/views/me/show.html.erb") &&
     (partitia_stock?("app/controllers/me_controller.rb") || File.exist?(File.join(destination_root, "app/views/me/show.rb")))
    partitia_app_file "app/controllers/me_controller.rb", PARTITIA_ME_CONTROLLER_PHLEX
    partitia_app_file "app/views/me/show.rb", PARTITIA_ME_VIEW_PHLEX
    remove_file "app/views/me/show.html.erb" if File.exist?(File.join(destination_root, "app/views/me/show.html.erb"))
  else
    # Without partitia-ui, or the ERB page is the app's own now: keep it ERB
    say_status :keep, "app/views/me/show.html.erb (yours: /me stays ERB)", :yellow if partitia_has?("ui")
    partitia_app_file "app/controllers/me_controller.rb", PARTITIA_ME_CONTROLLER
    partitia_app_file "app/views/me/show.html.erb", PARTITIA_ME_VIEW
  end
  routes = File.read(File.join(destination_root, "config/routes.rb"))
  route %(get "me", to: "me#show") unless routes.match?(/["']me#show["']/)
  # Land on it after signing in, after a failed sign-in (its reason) and after signing out (the
  # installer leaves these lines commented, defaulting to "/", where nothing shows the flash)
  initializer = "config/initializers/partitia_signin.rb"
  gsub_file initializer,
            /^# Partitia::Signin.after_sign_in_path  = "\/"$/,
            %(Partitia::Signin.after_sign_in_path  = "/me" # cnfs new: the sign-in check page)
  gsub_file initializer,
            /^# Partitia::Signin.after_failure_path  = "\/"$/,
            %(Partitia::Signin.after_failure_path  = "/me" # cnfs new: shows why a sign-in failed)
  gsub_file initializer,
            /^# Partitia::Signin.after_sign_out_path = "\/"$/,
            %(Partitia::Signin.after_sign_out_path = "/me" # cnfs new: shows "Signed out")
  # An initializer from before signin had the slot has no commented line for it
  return if File.read(File.join(destination_root, initializer)).match?(/^Partitia::Signin.after_failure_path/)

  append_to_file initializer, <<~RUBY

    # cnfs new: a failed sign-in lands on /me, which shows its reason (the flash)
    Partitia::Signin.after_failure_path  = "/me"
  RUBY
end

# --- partitia-ui (D9): the app's Tailwind, its layout on the shell, the shell's wiring ---------

def partitia_app_title = File.basename(destination_root).tr("_-", "  ").split.map(&:capitalize).join(" ")

def partitia_layout_kind
  @partitia_layout_kind ||= (tpl.config[:layout] || "phlex").to_s.tap do |kind|
    raise Thor::Error, "partitia: layout: #{kind}? (phlex or erb)" unless %w[phlex erb].include?(kind)
  end
end

# The app owns its Tailwind (tailwindcss-rails, as `rails new --css tailwind` would add it);
# partitia:ui:install then adds partitia-ui's sources and the design tokens to it
def partitia_tailwind_gem
  return unless partitia_has?("ui") && !partitia_gem_in_gemfile?("tailwindcss-rails")

  append_to_file "Gemfile", <<~RUBY

    # The app's Tailwind (partitia-ui's screens are styled with it; cnfs new)
    gem "tailwindcss-rails"
  RUBY
end

def partitia_tailwind_install
  return unless partitia_has?("ui")

  rails_command "tailwindcss:install", abort_on_failure: true unless File.exist?(File.join(destination_root, "app/assets/tailwind/application.css"))
  # cnfs server runs bin/dev without a TTY (scripts, agents): the watcher must not exit with stdin
  procfile = File.join(destination_root, "Procfile.dev")
  gsub_file "Procfile.dev", /^css: bin\/rails tailwindcss:watch$/, "css: bin/rails tailwindcss:watch[always]" if File.exist?(procfile)
end

PARTITIA_LAYOUT_PHLEX = <<~'RUBY'
  # The app's layout (cnfs new): its <head>, and partitia-ui's shell as the <body> (ADR 0008 §4):
  # the top bar with the navigation registry's items and the user menu, the flash, the page.
  # ApplicationController uses it (layout -> { Views::Layouts::Application }). The app's: change
  # the brand or the head, pass the shell options, or replace it (partitia-ui's README).
  class Views::Layouts::Application < Phlex::HTML
    include Phlex::Rails::Layout
    include Phlex::Rails::Helpers::ContentFor

    BRAND = "%<brand>s"

    def view_template
      doctype
      html do
        head do
          title { content_for(:title) || BRAND }
          meta(name: "viewport", content: "width=device-width,initial-scale=1")
          meta(name: "apple-mobile-web-app-capable", content: "yes")
          meta(name: "application-name", content: BRAND)
          meta(name: "mobile-web-app-capable", content: "yes")
          csrf_meta_tags
          csp_meta_tag
          yield(:head)
          link(rel: "icon", href: "/icon.png", type: "image/png")
          link(rel: "icon", href: "/icon.svg", type: "image/svg+xml")
          link(rel: "apple-touch-icon", href: "/icon.png")
          stylesheet_link_tag :app, "data-turbo-track": "reload"
          %<javascript>s
        end
        body do
          render Partitia::Ui::Shell.new(brand: BRAND) { yield }
        end
      end
    end
  end
RUBY

PARTITIA_SHELL_ERB = <<~'ERB'.freeze
  <body>
    <%# partitia-ui's shell (cnfs new, ADR 0008 §4): the top bar, the flash, the page %>
    <%= render Partitia::Ui::Shell.new(brand: "__BRAND__") do %>
      <%= yield %>
    <% end %>
  </body>
ERB

# The <body> of Rails' stock layout, and tailwindcss:install's version of it
PARTITIA_STOCK_BODIES = [
  %r{<body>\n\s*<%= yield %>\n\s*</body>},
  %r{<body>\n\s*<main class="container mx-auto mt-28 px-5 flex">\n\s*<%= yield %>\n\s*</main>\n\s*</body>}
].freeze

# Rails' stock application.html.erb, as rails new, importmap:install and tailwindcss:install
# leave it: what may be removed once the Phlex layout replaces it
def partitia_stock_erb_layout?(erb)
  normalized = erb.gsub(/content_for\(:title\) \|\| "[^"]*"/, "")
                  .gsub(/name="application-name" content="[^"]*"/, "")
                  .lines.reject { |l| l.match?(/javascript_importmap_tags|javascript_include_tag|stylesheet_link_tag "tailwind"/) }
                  .join.gsub(%r{<main class="container mx-auto mt-28 px-5 flex">\s*(<%= yield %>)\s*</main>}, '\1')
                  .gsub(/\s+/, " ").strip
  normalized == PARTITIA_STOCK_ERB_LAYOUT
end

PARTITIA_STOCK_ERB_LAYOUT = <<~ERB.gsub(/\s+/, " ").strip
  <!DOCTYPE html> <html> <head> <title><%= %></title>
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <meta name="apple-mobile-web-app-capable" content="yes"> <meta >
  <meta name="mobile-web-app-capable" content="yes"> <%= csrf_meta_tags %> <%= csp_meta_tag %>
  <%= yield :head %>
  <%# Enable PWA manifest for installable apps (make sure to enable in config/routes.rb too!) %>
  <%#= tag.link rel: "manifest", href: pwa_manifest_path(format: :json) %>
  <link rel="icon" href="/icon.png" type="image/png"> <link rel="icon" href="/icon.svg" type="image/svg+xml">
  <link rel="apple-touch-icon" href="/icon.png">
  <%# Includes all stylesheet files in app/assets/stylesheets %>
  <%= stylesheet_link_tag :app, "data-turbo-track": "reload" %>
  </head> <body> <%= yield %> </body> </html>
ERB

def partitia_javascript_tag
  if File.exist?(File.join(destination_root, "config/importmap.rb"))
    "javascript_importmap_tags"
  elsif File.exist?(File.join(destination_root, "app/javascript/application.js"))
    %(javascript_include_tag "application", "data-turbo-track": "reload", type: "module")
  else
    "# no JavaScript"
  end
end

# The app's layout on the shell: Phlex (default) or ERB (recipe `layout: erb`)
def partitia_layout
  return unless partitia_has?("ui")

  partitia_layout_kind == "erb" ? partitia_erb_layout : partitia_phlex_layout
end

def partitia_phlex_layout
  rb = "app/views/layouts/application.rb"
  erb = "app/views/layouts/application.html.erb"
  erb_path = File.join(destination_root, erb)
  if !File.exist?(File.join(destination_root, rb)) && File.exist?(erb_path) && !partitia_stock_erb_layout?(File.read(erb_path))
    return say_status(:keep, "#{erb} (yours: render Partitia::Ui::Shell in it, partitia-ui's README)", :yellow)
  end

  unless File.exist?(File.join(destination_root, rb))
    create_file rb, format(PARTITIA_LAYOUT_PHLEX, brand: partitia_app_title, javascript: partitia_javascript_tag)
  end
  remove_file erb if File.exist?(erb_path) && partitia_stock_erb_layout?(File.read(erb_path))

  controller = "app/controllers/application_controller.rb"
  if File.read(File.join(destination_root, controller)).match?(/^\s*layout\b/)
    say_status :identical, "#{controller} (layout)", :blue
  else
    inject_into_class controller, "ApplicationController",
                      "  # The app's layout (cnfs new): app/views/layouts/application.rb, partitia-ui's shell\n" \
                      "  layout -> { Views::Layouts::Application }\n\n"
  end
end

def partitia_erb_layout
  erb = "app/views/layouts/application.html.erb"
  path = File.join(destination_root, erb)
  return say_status(:keep, "#{erb} missing: no layout to put the shell in", :yellow) unless File.exist?(path)

  layout = File.read(path)
  return say_status(:identical, "#{erb} (the shell)", :blue) if layout.include?("Partitia::Ui::Shell")

  stock = PARTITIA_STOCK_BODIES.find { |body| layout.match?(body) }
  return say_status(:keep, "#{erb} (yours: render Partitia::Ui::Shell in it, partitia-ui's README)", :yellow) unless stock

  body = PARTITIA_SHELL_ERB.sub("__BRAND__", partitia_app_title).gsub(/^(?=.)/, "  ").strip
  gsub_file erb, stock, body
end

PARTITIA_ACTOR_WIRING_MARKER = "# cnfs new: the actor wired to partitia-iam"

# Who a request acts as and where a signed-out visitor signs in, once for the shell and every
# engine (partitia-support's actor seams, config/initializers/partitia_support.rb): the
# signed-in principal, and signin's sign-in
def partitia_actor_wiring
  return unless partitia_has?("iam")

  initializer = "config/initializers/partitia_support.rb"
  path = File.join(destination_root, initializer)
  return if File.exist?(path) && File.read(path).include?(PARTITIA_ACTOR_WIRING_MARKER)

  sign_in = if !partitia_has?("signin")
              nil
            elsif partitia_has?("tenanted", "ui")
              "->(controller_or_view) { controller_or_view.partitia_signin.login_path unless " \
                "Partitia::Ui.context.call(controller_or_view) == :platform } # the apex has no sign-in"
            else
              "->(controller_or_view) { controller_or_view.partitia_signin.login_path }"
            end
  wiring = <<~RUBY
    #{PARTITIA_ACTOR_WIRING_MARKER} (the app's: edit freely)
    # Who a request acts as, for the shell and every engine (default: the controller's
    # current_user, which partitia-iam's Authenticatable defines)
    Partitia::Support.current_actor = ->(_controller) { Partitia::Iam::Current.user }
  RUBY
  wiring += "# Where a signed-out visitor signs in (an engine's sign-in card, the shell's link)\n" \
            "Partitia::Support.sign_in_path  = #{sign_in}\n" if sign_in
  return create_file(initializer, "# partitia-support configuration (partitia-support's README)\n\n#{wiring}") unless File.exist?(path)

  append_to_file initializer, "\n#{wiring}"
end

PARTITIA_UI_WIRING_MARKER = "# cnfs new: the shell wired to partitia-iam and partitia-signin"

# The shell's sign-out (config/initializers/partitia_ui.rb, partitia:ui:install's) wired to
# signin, and /me in the menu; who is signed in and the sign-in link are partitia-support's
# actor seams (partitia_actor_wiring)
def partitia_ui_wiring
  return unless partitia_has?("ui", "iam", "signin")

  initializer = "config/initializers/partitia_ui.rb"
  return if File.read(File.join(destination_root, initializer)).include?(PARTITIA_UI_WIRING_MARKER)

  append_to_file initializer, <<~RUBY

    #{PARTITIA_UI_WIRING_MARKER} (the app's: edit freely)
    Partitia::Ui.sign_out_path = ->(view) { view.partitia_signin.logout_path }
    Partitia::Support.navigation.add(:main, :me, context: %i[default tenant], label: "navigation.me",
                                     path: "/me", icon: "user", order: 90)
  RUBY
end

# With iam, every request knows who is signed in (Partitia::Iam::Current.user): the shell's user
# menu and engines' screens (chatter's participant) read it on any page, not only /me. An
# anonymous request does no query. With tenanted it goes after TenantResolution, whose filter
# must select the tenant's database first.
def partitia_authenticatable
  return unless partitia_has?("iam")

  controller = "app/controllers/application_controller.rb"
  return say_status(:identical, "#{controller} (Partitia::Iam::Authenticatable)", :blue) if
    File.read(File.join(destination_root, controller)).include?("Partitia::Iam::Authenticatable")

  line = "  # Who is signed in, on every request (cnfs new): Partitia::Iam::Current.user, current_user\n" \
         "  include Partitia::Iam::Authenticatable\n\n"
  # After the tenant is resolved (the principal is in the tenant's database): its filter first
  tenancy = /^\s*include Partitia::Tenanted::TenantResolution\n/
  if File.read(File.join(destination_root, controller)).match?(tenancy)
    insert_into_file controller, line, after: tenancy
  else
    inject_into_class controller, "ApplicationController", line
  end
end

PARTITIA_CHATTER_WIRING_MARKER = "# cnfs new: chatter wired to partitia-iam"

# appwork-chatter's own seams (config/initializers/appwork_chatter.rb, its installer's) wired to
# partitia-iam: principals chat (the actor is one, partitia_actor_wiring), and any human
# principal is someone to message
def partitia_chatter_wiring
  return unless partitia_has?("appwork-chatter", "iam")

  initializer = "config/initializers/appwork_chatter.rb"
  return if File.read(File.join(destination_root, initializer)).include?(PARTITIA_CHATTER_WIRING_MARKER)

  append_to_file initializer, <<~RUBY

    #{PARTITIA_CHATTER_WIRING_MARKER} (the app's: edit freely)
    Partitia::Support.extend_model "Partitia::Iam::Principal", with: "Appwork::Chatter::Participant"
    Appwork::Chatter.participant_candidates = -> { Partitia::Iam::HumanPrincipal.order(:name).to_a }
  RUBY
end

PARTITIA_CONSOLE_GUARD_MARKER = "# cnfs new: the platform console in development"

# The tenant console's guard denies until the app decides (partitia-tenanted). The platform has
# no sign-in yet (a host entry point), so a demo opens it in development, from this machine only.
def partitia_console_guard
  return unless partitia_has?("ui", "tenanted")

  initializer = "config/initializers/partitia_tenanted.rb"
  return if File.read(File.join(destination_root, initializer)).include?(PARTITIA_CONSOLE_GUARD_MARKER)

  append_to_file initializer, <<~RUBY

    #{PARTITIA_CONSOLE_GUARD_MARKER} (/console/tenants) is open to requests from this
    # machine only, so the demo can manage tenants before the platform has a sign-in. Everywhere
    # else it keeps the default, deny. Replace it with a real check (a platform principal) before
    # deploying.
    Partitia::Tenanted.platform_console_guard = -> do
      head :forbidden unless Rails.env.development? && request.local?
    end
  RUBY
end

# What the first sign-in needs (signin fails closed: root claims itself with its link token)
def partitia_first_sign_in_note
  return unless partitia_has?("iam", "signin")

  tenant = partitia_has?("tenanted") ? " TENANT=#{partitia_tenants.first || '<subdomain>'}" : ""
  host = partitia_has?("tenanted") ? "#{partitia_tenants.first || '<subdomain>'}.localhost" : "localhost"
  say ""
  say "First sign-in (root claims itself; signin's policy is invite-only):", :green
  say "  cnfs up   # brings up and binds its pcm services (its cnfs/cnfs.yml's services:), then serves it"
  say "  cnfs bootstrap#{tenant.empty? ? '' : " --tenant #{partitia_tenants.first || '<subdomain>'}"}   # prints LOGIN_URL=<url with a link token>, single use"
  say "  open LOGIN_URL (http://#{host}:3000/auth/login?link_token=<token>), sign in to Authentik; you land on /me"
  say "  cnfs smoke --login#{tenant.empty? ? '' : " --host #{host}"} does the same headless, as Authentik's akadmin"
end

# Each engine's installer (<prefix>:<dir>:install), in the catalog's order; dev has none (Q1)
def partitia_install
  partitia_tailwind_install
  # Before the installers, so partitia:ui:install finds the shell in it
  partitia_layout
  partitia_resolution.installers.each do |installer|
    rails_command "generate #{installer}", abort_on_failure: true
  end
  rails_command "generate partitia:support:telemetry", abort_on_failure: true if partitia_telemetry?
  # database.yml is wired now: support's boot check holds again
  ENV.delete("PARTITIA_SUPPORT_INSTALLING")
  partitia_me_page
  partitia_authenticatable
  partitia_actor_wiring
  partitia_ui_wiring
  partitia_chatter_wiring
  partitia_console_guard
  rails_command "db:prepare", abort_on_failure: true
  partitia_seed_tenants if partitia_has?("tenanted") && partitia_tenants.any?
  partitia_seed_recipe
  partitia_rubocop
  rails_command "db:seed", abort_on_failure: true if partitia_seeded?
  partitia_first_sign_in_note
end

# What the catalog made of the recipe
def partitia_say_resolution
  r = partitia_resolution
  say_status :engines, "#{r.tenancy}-tenant: #{r.engines.join(', ')}", :green
  r.added.each { |e| say_status :added, "#{e.name} (#{r.reasons[e.name]})", :green }
  say_status :order, (r.installers + (partitia_telemetry? ? %w[partitia:support:telemetry] : [])).join(", "), :green
end

# Read now: other templates' after_bundle blocks change tpl before this one's runs
partitia_engines
partitia_tenancy
partitia_tenants
partitia_layout_kind
partitia_seeds
partitia_telemetry_wanted

if partitia_engines.empty?
  say "partitia: the recipe selects no engines (templates.partitia.engines)", :yellow
elsif !app?
  say "partitia: engines are installed into apps, not plugins; skipped", :yellow
else
  # Resolved before anything is written: an unknown or unlinked engine, a tenancy clash or an
  # install-order cycle stops here
  partitia_say_resolution
  # Every step until the installers have wired database.yml boots an app that does not read the
  # engines' migrations yet (Rails' own installs, then support's installer itself): support's boot
  # check logs instead of failing it meanwhile
  ENV["PARTITIA_SUPPORT_INSTALLING"] = "1"
  partitia_add_gems
  partitia_tailwind_gem
  partitia_record_recipe
  partitia_ignore_local_secrets
  after_bundle { partitia_install }
end
