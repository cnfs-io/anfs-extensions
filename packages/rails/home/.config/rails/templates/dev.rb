# frozen_string_literal: true

# Guard check if this template was invoked by the main template or on CLI with -m
unless defined?(config_x)
  require Pathname.new(ENV.fetch("XDG_CONFIG_HOME", "#{Dir.home}/.config")).join("rails/lib")
  validate_context
end

set_template(__FILE__, self)

tpl.gem("flipper", install: :skip)
tpl.gem("lockbox", install: :skip)
tpl.gem("okcomputer", install: :skip)
tpl.gem("pry-rails", install: :optional)
tpl.gem("amazing_print", install: :optional)
# tpl.gem("dink", install: :required, gemspec: true, requirements: ["> 2", "< 3"])

tpl.gem_group :development do
  gem('ruby-lsp-rails', require: false)
end

# Tests are Rails' Minitest (rails new's default), with FactoryBot's factories in test/factories
tpl.gem_group :development, :test do
  gem('factory_bot_rails')
end

after_bundling(__FILE__) do
  test_helper = 'test/test_helper.rb'
  path = File.expand_path(test_helper, destination_root)
  if tpl.selected_gems.include?('factory_bot_rails') && File.exist?(path) &&
     !File.read(path).include?('FactoryBot::Syntax::Methods')
    if File.read(path).include?("    fixtures :all\n")
      inject_into_file test_helper, after: "    fixtures :all\n" do
        "\n    # FactoryBot's create, build, attributes_for (test/factories)\n    include FactoryBot::Syntax::Methods\n"
      end
    else
      append_to_file test_helper, <<~RUBY

        # FactoryBot's create, build, attributes_for (test/factories)
        class ActiveSupport::TestCase
          include FactoryBot::Syntax::Methods
        end
      RUBY
    end
  end
end

tpl.apply
