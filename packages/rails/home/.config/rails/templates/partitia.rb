# frozen_string_literal: true

# partitia.rb: wire an app with the engines its recipe selects (ROADMAP D5, D6.5).
#
# The recipe is the answers file (`cnfs new single <name>`: recipes/single.yml):
#
#   templates:
#     partitia:
#       engines: [support, dev, telemetry, iam, cognito]   # + tenanted for multi
#       tenancy: multi                                     # optional: single or multi
#       tenants: [acme]                                    # demo tenants (with tenanted)
#
# The recipe names the engines asked for, by short name (iam, okf) or gem name (appwork-okf);
# partitia's and appwork's alike. The engine catalog (catalog.rb beside these templates: each
# linked engine's gemspec metadata, partitia.requires, .tenancy, .install_after...) adds what
# they require, checks tenancy, and orders the installers (tenanted first: support installs after
# it). Each engine is added to the Gemfile by gem name, from gem-local's links
# ($RUBY_LOCAL_GEMS_HOME, `gem-local list`), then bundled; the installers run in that order,
# then db:prepare, then (with tenanted) db:seed provisions the platform database and the demo
# tenants. The app records its recipe in ./partitia.yml, so
# `cnfs template apply partitia` in it does the same again; the installers are idempotent, so a
# second run changes nothing. With iam and cognito it adds /me, the page a sign-in is checked on
# (D6), and ends with how the first sign-in goes (root's bootstrap link token).

# Guard check if this template was invoked by the main template or on CLI with -m
unless defined?(tpl)
  require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/lib")
  validate_context
end

require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/catalog").to_s

set_template(__FILE__, self)

# The engines the recipe asks for, as it names them
def partitia_engines
  @partitia_engines ||= Array(tpl.config[:engines]).map(&:to_s)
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

# The Gemfile reads gem-local's home when bundler runs, so no path into anyone's home is written
# into it
def partitia_add_gems
  engines = partitia_resolution.engines
  missing = engines.reject { |e| partitia_gem_in_gemfile?(e.name) }
  return say_status(:identical, "Gemfile (#{engines.join(', ')})", :blue) if missing.empty?

  gemfile = File.read(File.join(destination_root, "Gemfile"))
  unless gemfile.include?("partitia_gems =")
    append_to_file "Gemfile", <<~RUBY

      # Partitia's engines, by gem name from gem-local's links (gem-local list)
      partitia_gems = ENV.fetch("RUBY_LOCAL_GEMS_HOME") { File.join(ENV.fetch("XDG_DATA_HOME") { File.join(Dir.home, ".local/share") }, "gems") }
    RUBY
  end
  missing.each do |engine|
    line = %(gem "#{engine.name}", path: "\#{partitia_gems}/#{engine.name}")
    # partitia.groups (dev's: development test)
    line = "group #{engine.groups.map { |g| ":#{g}" }.join(', ')} do\n  #{line}\nend" if engine.groups.any?
    append_to_file "Gemfile", "#{line}\n"
  end
end

# Where the app was made from, so cnfs list shows it and a later apply reads the same engines
def partitia_record_recipe
  path = File.join(destination_root, "partitia.yml")
  return if File.exist?(path)

  recipe = if (file = recipe_file) then file.basename(".yml").to_s
           elsif init_path.join("#{app_name}.yml").exist? then app_name
           end
  section = { "engines" => partitia_engines }
  section["tenancy"] = partitia_tenancy if partitia_tenancy
  section["tenants"] = partitia_tenants unless partitia_tenants.empty?
  doc = { "recipe" => recipe, "templates" => { "partitia" => section } }.compact
  create_file "partitia.yml", <<~YAML
    # The recipe this app was made from (cnfs new). The Rails templates in ~/.config/rails read
    # it again when one is applied here: cnfs template apply partitia
    #{YAML.dump(doc).delete_prefix("---\n").chomp}
  YAML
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
    #{partitia_tenants.inspect}.each do |subdomain|
      Partitia::Tenanted::Tenant.find_or_create_by!(subdomain: subdomain) do |tenant|
        tenant.name = subdomain.capitalize
        tenant.owner_email = "owner@\#{subdomain}.test"
      end
    end
  RUBY
end

# The page a sign-in is checked on (ROADMAP D6): /me requires sign-in (to the IdP when signed
# out) and shows who is signed in, from which database. cognito lands there after sign-in, and
# after a failed one (after_failure_path), whose reason it shows from the flash. Tiny ERB on
# purpose: the app's UI is partitia-ui's (D9). App-owned: written once, and replaced later only
# while it is still a version this template wrote (PARTITIA_ME_STOCK), so a second apply changes
# nothing and an app's own edits are kept.
PARTITIA_ME_CONTROLLER = <<~RUBY
  # Who is signed in (cnfs new, ROADMAP D6): the page to check a sign-in on. The app's UI is
  # partitia-ui's (D9).
  class MeController < ApplicationController
    include Partitia::Iam::Authenticatable

    def show
      # A failed sign-in lands here with its reason (cognito's after_failure_path): show it
      return redirect_to(partitia_cognito.login_path) unless current_user || flash[:alert]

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
    <%= button_to "Sign out", partitia_cognito.logout_path, method: :delete %>
  <% else %>
    <h1>Not signed in</h1>
    <p><%= link_to "Sign in", partitia_cognito.login_path %></p>
  <% end %>
ERB

# What earlier versions of this template wrote, which it may replace
PARTITIA_ME_STOCK = {
  "app/controllers/me_controller.rb" => [<<~RUBY],
    # Who is signed in (cnfs new, ROADMAP D6): the page to check a sign-in on. The app's UI is D7's.
    class MeController < ApplicationController
      include Partitia::Iam::Authenticatable

      def show
        return redirect_to(partitia_cognito.login_path) unless current_user

        # The database the principal was read from: the tenant's, with partitia-tenanted
        @database = Partitia::Iam::Principal.connection_db_config.database
      end
    end
  RUBY
  "app/views/me/show.html.erb" => [<<~ERB]
    <h1>Signed in</h1>
    <dl>
      <dt>Name</dt><dd id="name"><%= current_user.name %></dd>
      <dt>Email</dt><dd id="email"><%= current_user.email %></dd>
      <dt>Principal</dt><dd id="principal"><%= current_user.to_urn %><%= " (root)" if current_user.root? %></dd>
      <dt>Database</dt><dd id="database"><%= @database %></dd>
    </dl>
    <%= button_to "Sign out", partitia_cognito.logout_path, method: :delete %>
  ERB
}.freeze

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
  return unless partitia_has?("iam", "cognito")

  partitia_app_file "app/controllers/me_controller.rb", PARTITIA_ME_CONTROLLER
  partitia_app_file "app/views/me/show.html.erb", PARTITIA_ME_VIEW
  routes = File.read(File.join(destination_root, "config/routes.rb"))
  route %(get "me", to: "me#show") unless routes.match?(/["']me#show["']/)
  # Land on it after signing in, and after a failed sign-in with its reason (the installer leaves
  # these lines commented, defaulting to "/", where nothing shows the flash)
  initializer = "config/initializers/partitia_cognito.rb"
  gsub_file initializer,
            /^# Partitia::Cognito.after_sign_in_path  = "\/"$/,
            %(Partitia::Cognito.after_sign_in_path  = "/me" # cnfs new: the sign-in check page)
  gsub_file initializer,
            /^# Partitia::Cognito.after_failure_path  = "\/"$/,
            %(Partitia::Cognito.after_failure_path  = "/me" # cnfs new: shows why a sign-in failed)
  # An initializer from before cognito had the slot has no commented line for it
  return if File.read(File.join(destination_root, initializer)).match?(/^Partitia::Cognito.after_failure_path/)

  append_to_file initializer, <<~RUBY

    # cnfs new: a failed sign-in lands on /me, which shows its reason (the flash)
    Partitia::Cognito.after_failure_path  = "/me"
  RUBY
end

# What the first sign-in needs (cognito fails closed: root claims itself with its link token)
def partitia_first_sign_in_note
  return unless partitia_has?("iam", "cognito")

  tenant = partitia_has?("tenanted") ? " TENANT=#{partitia_tenants.first || '<subdomain>'}" : ""
  host = partitia_has?("tenanted") ? "#{partitia_tenants.first || '<subdomain>'}.localhost" : "localhost"
  say ""
  say "First sign-in (root claims itself; cognito's policy is invite-only):", :green
  say "  cnfs services && cnfs server"
  say "  cnfs bootstrap#{tenant.empty? ? '' : " --tenant #{partitia_tenants.first || '<subdomain>'}"}   # prints LOGIN_URL=<url with a link token>, single use"
  say "  open LOGIN_URL (http://#{host}:3000/auth/login?link_token=<token>), sign in to Authentik; you land on /me"
  say "  cnfs smoke --login#{tenant.empty? ? '' : " --host #{host}"} does the same headless, as Authentik's akadmin"
end

# Each engine's installer (<prefix>:<dir>:install), in the catalog's order; dev has none (Q1)
def partitia_install
  partitia_resolution.installers.each do |installer|
    rails_command "generate #{installer}", abort_on_failure: true
  end
  partitia_me_page
  rails_command "db:prepare", abort_on_failure: true
  if partitia_has?("tenanted") && partitia_tenants.any?
    partitia_seed_tenants
    rails_command "db:seed", abort_on_failure: true
  end
  partitia_first_sign_in_note
end

# What the catalog made of the recipe
def partitia_say_resolution
  r = partitia_resolution
  say_status :engines, "#{r.tenancy}-tenant: #{r.engines.join(', ')}", :green
  r.added.each { |e| say_status :added, "#{e.name} (#{r.reasons[e.name]})", :green }
  say_status :order, r.installers.join(", "), :green
end

# Read now: other templates' after_bundle blocks change tpl before this one's runs
partitia_engines
partitia_tenancy
partitia_tenants

if partitia_engines.empty?
  say "partitia: the recipe selects no engines (templates.partitia.engines)", :yellow
elsif !app?
  say "partitia: engines are installed into apps, not plugins; skipped", :yellow
else
  # Resolved before anything is written: an unknown or unlinked engine, a tenancy clash or an
  # install-order cycle stops here
  partitia_say_resolution
  partitia_add_gems
  partitia_record_recipe
  partitia_ignore_local_secrets
  after_bundle { partitia_install }
end
