# frozen_string_literal: true

# partitia.rb: wire an app with the partitia engines its recipe selects (ROADMAP D5).
#
# The recipe is the answers file (`cnfs new single <name>`: recipes/single.yml):
#
#   templates:
#     partitia:
#       engines: [support, dev, telemetry, iam, cognito]   # + tenanted for multi
#       tenants: [acme]                                    # demo tenants (with tenanted)
#
# Each engine is added to the Gemfile by gem name, from gem-local's links ($RUBY_LOCAL_GEMS_HOME,
# `gem-local list`), then bundled; its installer runs in the D3 order (tenanted first, while
# database.yml is still stock), then db:prepare, then (with tenanted) db:seed provisions the
# platform database and the demo tenants. The app records its recipe in ./partitia.yml, so
# `cnfs template apply partitia` in it does the same again; the installers are idempotent, so a
# second run changes nothing. With iam and cognito it adds /me, the page a sign-in is checked on
# (D6), and ends with how the first sign-in goes (root's bootstrap link token).

# Guard check if this template was invoked by the main template or on CLI with -m
unless defined?(tpl)
  require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/lib")
  validate_context
end

set_template(__FILE__, self)

# Engines in install order: tenanted before anything that edits database.yml. dev has no
# installer (ARCHITECTURE Q1).
def partitia_known_engines = %w[tenanted support dev telemetry iam cognito]

def partitia_engines
  @partitia_engines ||= Array(tpl.config[:engines]).map(&:to_s)
end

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
  missing = partitia_engines.reject { |e| partitia_gem_in_gemfile?("partitia-#{e}") }
  return say_status(:identical, "Gemfile (partitia-#{partitia_engines.join(', partitia-')})", :blue) if missing.empty?

  gemfile = File.read(File.join(destination_root, "Gemfile"))
  unless gemfile.include?("partitia_gems =")
    append_to_file "Gemfile", <<~RUBY

      # Partitia's engines, by gem name from gem-local's links (gem-local list)
      partitia_gems = ENV.fetch("RUBY_LOCAL_GEMS_HOME") { File.join(ENV.fetch("XDG_DATA_HOME") { File.join(Dir.home, ".local/share") }, "gems") }
    RUBY
  end
  missing.each do |engine|
    line = %(gem "partitia-#{engine}", path: "\#{partitia_gems}/partitia-#{engine}")
    line = "group :development, :test do\n  #{line}\nend" if engine == "dev"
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
# out) and shows who is signed in, from which database. cognito lands there after sign-in. Tiny ERB
# on purpose: the app's UI is D7's (Phlex). App-owned, written once.
def partitia_me_page
  return unless (%w[iam cognito] - partitia_engines).empty?

  unless File.exist?(File.join(destination_root, "app/controllers/me_controller.rb"))
    create_file "app/controllers/me_controller.rb", <<~RUBY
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
  end
  unless File.exist?(File.join(destination_root, "app/views/me/show.html.erb"))
    create_file "app/views/me/show.html.erb", <<~ERB
      <h1>Signed in</h1>
      <dl>
        <dt>Name</dt><dd id="name"><%= current_user.name %></dd>
        <dt>Email</dt><dd id="email"><%= current_user.email %></dd>
        <dt>Principal</dt><dd id="principal"><%= current_user.to_urn %><%= " (root)" if current_user.root? %></dd>
        <dt>Database</dt><dd id="database"><%= @database %></dd>
      </dl>
      <%= button_to "Sign out", partitia_cognito.logout_path, method: :delete %>
    ERB
  end
  routes = File.read(File.join(destination_root, "config/routes.rb"))
  route %(get "me", to: "me#show") unless routes.match?(/["']me#show["']/)
  # Land on it after signing in (the installer leaves this line commented, defaulting to "/")
  gsub_file "config/initializers/partitia_cognito.rb",
            /^# Partitia::Cognito.after_sign_in_path  = "\/"$/,
            %(Partitia::Cognito.after_sign_in_path  = "/me" # cnfs new: the sign-in check page)
end

# What the first sign-in needs (cognito fails closed: root claims itself with its link token)
def partitia_first_sign_in_note
  return unless (%w[iam cognito] - partitia_engines).empty?

  tenant = partitia_engines.include?("tenanted") ? " TENANT=#{partitia_tenants.first || '<subdomain>'}" : ""
  host = partitia_engines.include?("tenanted") ? "#{partitia_tenants.first || '<subdomain>'}.localhost" : "localhost"
  say ""
  say "First sign-in (root claims itself; cognito's policy is invite-only):", :green
  say "  cnfs services && cnfs server"
  say "  bin/rails partitia:iam:bootstrap#{tenant}   # prints LINK_TOKEN=<token>, single use"
  say "  open http://#{host}:3000/auth/login?link_token=<token>, sign in to Authentik; you land on /me"
  say "  cnfs smoke --login#{tenant.empty? ? '' : " --host #{host}"} does the same headless, as Authentik's akadmin"
end

def partitia_install
  (partitia_known_engines - %w[dev]).each do |engine|
    next unless partitia_engines.include?(engine)

    rails_command "generate partitia:#{engine}:install", abort_on_failure: true
  end
  partitia_me_page
  rails_command "db:prepare", abort_on_failure: true
  if partitia_engines.include?("tenanted") && partitia_tenants.any?
    partitia_seed_tenants
    rails_command "db:seed", abort_on_failure: true
  end
  partitia_first_sign_in_note
end

# Read now: other templates' after_bundle blocks change tpl before this one's runs
partitia_engines
partitia_tenants

if partitia_engines.empty?
  say "partitia: the recipe selects no engines (templates.partitia.engines)", :yellow
elsif !app?
  say "partitia: engines are installed into apps, not plugins; skipped", :yellow
else
  unknown = partitia_engines - partitia_known_engines
  raise Thor::Error, "partitia: no such engine: #{unknown.join(', ')} (#{partitia_known_engines.join(', ')})" if unknown.any?

  absent = partitia_engines.reject { |e| File.exist?(File.join(partitia_gems_home, "partitia-#{e}", "partitia-#{e}.gemspec")) }
  if absent.any?
    raise Thor::Error, "partitia: not linked in #{partitia_gems_home}: partitia-#{absent.join(', partitia-')} " \
                       "(gem-local build)"
  end

  partitia_add_gems
  partitia_record_recipe
  partitia_ignore_local_secrets
  after_bundle { partitia_install }
end
