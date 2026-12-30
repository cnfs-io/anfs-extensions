# frozen_string_literal: true

# What a recipe may say (home/.config/rails/lib.rb's check_config, Template#accepts) and what the
# templates make of it, offline: main.rb over a temp recipe, as rails new runs it, on an app of a
# Gemfile. Run by cnfs.bats; alone: ruby packages/rails/tests/recipe_test.rb

require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"

class RecipeTest < Minitest::Test
  CONFIG = File.expand_path("../home/.config", __dir__)

  # lib.rb defines its methods on every object, so a process of its own: the templates, the first
  # after_bundle block (dev's, by name), then partitia's telemetry answer, as its own block reads it
  RUN = <<~'RUBY'
    require "thor"
    require "thor/group"
    class AppGenerator < Thor::Group
      include Thor::Actions
      def self.exit_on_failure? = true
      def self.source_root = "/"
      no_commands do
        def after_bundle(&block) = (@blocks ||= []) << block
        def yes?(*) = false
        def gem(*) = nil
        def gem_group(*) = nil
        def run_first_block = instance_eval(&@blocks.first)
      end
    end
    class String
      def demodulize = split("::").last
    end
    generator = AppGenerator.new([], { quiet: true }, destination_root: ARGV[0])
    begin
      generator.apply(File.join(ENV["XDG_CONFIG_HOME"], "rails/main.rb"))
      generator.run_first_block
      puts "telemetry: #{generator.send(:partitia_telemetry?)}"
    rescue Thor::Error => e
      warn e.message
      exit 1
    end
  RUBY

  def setup
    @tmp = Dir.mktmpdir("recipe")
    @app = File.join(@tmp, "apps/shop")
    FileUtils.mkdir_p([@app, File.join(@tmp, "gems/partitia-support")])
    File.write(File.join(@app, "Gemfile"), %(source "https://rubygems.org"\n))
    FileUtils.touch(File.join(@app, ".gitignore"))
    File.write(File.join(@tmp, "gems/partitia-support/partitia-support.gemspec"), <<~RUBY)
      Gem::Specification.new do |s|
        s.name = "partitia-support"
        s.version = "0.2.0"
        s.summary = "test"
        s.authors = ["test"]
        s.metadata["partitia.tenancy"] = "any"
      end
    RUBY
  end

  def teardown = FileUtils.rm_rf(@tmp)

  # main.rb with this recipe, the app's copy of one before it gone: its output, stderr and whether it passed
  def generate(recipe)
    FileUtils.rm_rf(File.join(@app, "cnfs"))
    File.write(File.join(@tmp, "recipe.yml"), recipe)
    env = { "XDG_CONFIG_HOME" => CONFIG, "XDG_DATA_HOME" => @tmp, "CNFS_RECIPE" => File.join(@tmp, "recipe.yml"),
            "RUBY_LOCAL_GEMS_HOME" => File.join(@tmp, "gems"), "CNFS_GEM_SOURCE" => "local", "BUNDLE_GEMFILE" => File.join(@app, "Gemfile") }
    out, err, status = Open3.capture3(env, "ruby", "-e", RUN, @app)
    [out, err, status.success?]
  end

  # dev's block runs before partitia's, and leaves its own answers current
  def test_telemetry_false_is_partitia_s_answer_whatever_runs_before_it
    out, err, ok = generate(<<~YAML)
      templates:
        partitia:
          engines: [support]
          telemetry: false
        dev: {}
    YAML
    assert ok, err
    assert_includes out, "telemetry: false"
    out, err, = generate("templates: {partitia: {engines: [support]}, dev: {}}")
    assert_includes out, "telemetry: true", err
  end

  def test_what_cnfs_reads_of_a_recipe_passes
    _, err, ok = generate("recipe: shop\nservices: [authentik]\ntemplates: {partitia: {engines: [support]}}")
    assert ok, err
  end

  def test_a_key_nothing_reads_is_an_error_naming_those_that_are
    { "telemetry: false\ntemplates: {}" =>
        /the recipe: nothing reads telemetry \(there are: config, templates, recipe, services; a template's own go under templates/,
      "config: {strcit: yes}" => /the recipe's config: nothing reads strcit \(there are: strict\)/,
      "templates: {partita: {}}" => /the recipe's templates: nothing reads partita \(there are: .*partitia/,
      "templates: {partitia: {engines: [support], telemtry: false}}" =>
        /the recipe's templates.partitia: nothing reads telemtry \(there are: engines, telemetry, tenancy/,
      "templates: {partitia: {engines: [support]}, dev: {telemetry: false}}" =>
        /the recipe's templates.dev: nothing reads telemetry \(there are: gems\)/ }.each do |recipe, message|
      _, err, ok = generate(recipe)
      refute ok, recipe
      assert_match message, err
      assert_equal %(source "https://rubygems.org"\n), File.read(File.join(@app, "Gemfile"))
    end
  end
end
