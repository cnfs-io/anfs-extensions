# frozen_string_literal: true

# Where the partitia template takes the engines from (CNFS_GEM_SOURCE; home/.config/rails/templates/
# partitia.rb), offline: the template applied to an app of a Gemfile, over a temp gem-local home of
# made-up engines, and the Gemfile it leaves read by Bundler, which fetches nothing. Run by
# cnfs.bats; alone: ruby packages/rails/tests/gem_source_test.rb

require "minitest/autorun"
require "bundler"
require "fileutils"
require "thor"
require "thor/group"
require "tmpdir"
require "yaml"

class GemSourceTest < Minitest::Test
  CONFIG = File.expand_path("../home/.config", __dir__)
  TEMPLATE = File.join(CONFIG, "rails/templates/partitia.rb")
  VARS = %w[XDG_CONFIG_HOME RUBY_LOCAL_GEMS_HOME CNFS_GEM_SOURCE CNFS_GEMS_URL PARTITIA_SUPPORT_INSTALLING].freeze
  PARTITIA = "https://github.com/cnfs-io/partitia"
  APPWORK = "https://github.com/cnfs-io/appwork"

  # What rails new's generator and lib.rb give a template; the installers (after_bundle) do not run
  class Generator < Thor::Group
    include Thor::Actions

    attr_accessor :engines

    def self.exit_on_failure? = true

    no_commands do
      def tpl = @tpl ||= Struct.new(:config) { def accepts(*) = nil }.new({ engines: engines })
      def set_template(*) = tpl
      def app? = true
      def recipe_file = nil
      def after_bundle = nil
      def apply_template(file) = instance_eval(File.read(file), file)
    end
  end

  def setup
    @env = VARS.to_h { |v| [v, ENV[v]] }
    @tmp = Dir.mktmpdir("gem-source")
    @gems = File.join(@tmp, "gems")
    @app = File.join(@tmp, "app")
    FileUtils.mkdir_p(@app)
    File.write(gemfile, %(source "https://rubygems.org"\n))
    FileUtils.touch(File.join(@app, ".gitignore"))
    VARS.each { |v| ENV.delete(v) }
    ENV["XDG_CONFIG_HOME"] = CONFIG
    ENV["RUBY_LOCAL_GEMS_HOME"] = @gems
    engine!("partitia-support", "0.2.0", "#{PARTITIA}/tree/main/support")
    engine!("partitia-dev", "0.2.0", "#{PARTITIA}/tree/main/dev", "groups" => "development test")
    engine!("partitia-iam", "0.2.0", "#{PARTITIA}/tree/main/iam", "requires" => "partitia-support")
    engine!("appwork-crm", "0.3.1", "#{APPWORK}/tree/main/crm", "requires" => "partitia-support")
    engine!("appwork-odd", "0.1.0", "git@github.com:cnfs-io/odd.git")
  end

  def teardown
    @env.each { |k, v| ENV[k] = v }
    FileUtils.rm_rf(@tmp)
  end

  def gemfile = File.join(@app, "Gemfile")

  def engine!(name, version, uri, meta = {}, needs = {})
    dir = File.join(@gems, name)
    FileUtils.mkdir_p(dir)
    lines = { "tenancy" => "any" }.merge(meta).map { |k, v| %(  s.metadata["partitia.#{k}"] = #{v.inspect}) }
    lines += needs.map { |gem, version| "  s.add_dependency #{gem.inspect}, #{version.inspect}" }
    File.write(File.join(dir, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |s|
        s.name = #{name.inspect}
        s.version = #{version.inspect}
        s.summary = "test"
        s.authors = ["test"]
        s.metadata["source_code_uri"] = #{uri.inspect}
      #{lines.join("\n")}
      end
    RUBY
  end

  def apply(source, engines)
    ENV["CNFS_GEM_SOURCE"] = source
    generator = Generator.new([], { quiet: true }, destination_root: @app)
    generator.engines = engines
    capture_io { generator.apply_template(TEMPLATE) }
    File.read(gemfile)
  end

  # The Gemfile as Bundler reads it: gem name => its dependency
  def bundled
    dsl = Bundler::Dsl.new
    dsl.eval_gemfile(Pathname.new(gemfile))
    dsl.dependencies.to_h { |d| [d.name, d] }
  end

  def test_git_names_each_repository_s_release_tag
    text = apply("git", %w[support dev iam crm])
    deps = bundled

    assert_equal %w[appwork-crm partitia-dev partitia-iam partitia-support], deps.keys.sort
    deps.each_value { |d| assert_instance_of Bundler::Source::Git, d.source, d.name }
    assert_equal [PARTITIA, "v0.2.0"], deps["partitia-iam"].source.options.values_at("uri", "tag")
    assert_equal [APPWORK, "v0.3.1"], deps["appwork-crm"].source.options.values_at("uri", "tag")
    # The engines of one repository are one source: cloned once, locked together
    assert_equal deps["partitia-support"].source, deps["partitia-dev"].source
    assert_equal %i[development test], deps["partitia-dev"].groups
    assert_equal 2, text.scan(/^git "/).size
    refute_match(/localhost|partitia_gems/, text)
  end

  def test_git_needs_a_public_repository
    error = assert_raises(Thor::Error) { apply("git", %w[odd]) }
    assert_match(/appwork-odd's gemspec names no https repository/, error.message)
    assert_equal %(source "https://rubygems.org"\n), File.read(gemfile)
  end

  def test_git_refuses_an_engine_that_needs_an_unreleased_gem
    engine!("partitia-anfs", "0.2.0", "#{PARTITIA}/tree/main/anfs", {}, { "rails" => "~> 8.1", "anfs-sdk" => "~> 0.52.0.dev" })
    error = assert_raises(Thor::Error) { apply("git", %w[support anfs]) }
    assert_match(/partitia-anfs needs unreleased gems \(anfs-sdk ~> 0\.52\.0\.dev\)/, error.message)
    assert_equal %(source "https://rubygems.org"\n), File.read(gemfile)
  end

  # Working on the gems themselves is what local is for: what an engine needs unreleased, and what
  # that needs in turn, is linked too
  def test_local_takes_the_unreleased_gems_an_engine_needs_from_their_links
    engine!("partitia-anfs", "0.2.0", "#{PARTITIA}/tree/main/anfs", {}, { "rails" => "~> 8.1", "anfs-model" => "~> 0.52.0.dev" })
    engine!("anfs-model", "0.52.0.dev", "", {}, { "globalid" => ">= 1.2", "anfs-sdk" => "0.52.0.dev" })
    engine!("anfs-sdk", "0.52.0.dev", "")
    text = apply("local", %w[support anfs])
    assert_equal %w[anfs-model anfs-sdk partitia-anfs partitia-support], bundled.keys.sort
    %w[anfs-model anfs-sdk].each { |name| assert_equal File.join(@gems, name), bundled[name].source.path.to_s }
    assert_equal text, apply("local", %w[support anfs])
    refute_includes apply("local", %w[support]), "globalid"
  end

  def test_local_says_which_unreleased_gem_is_not_linked
    engine!("partitia-anfs", "0.2.0", "#{PARTITIA}/tree/main/anfs", {}, { "anfs-sdk" => "~> 0.52.0.dev" })
    error = assert_raises(Thor::Error) { apply("local", %w[support anfs]) }
    assert_match(/partitia-anfs needs anfs-sdk \(~> 0\.52\.0\.dev\), which is not released and not linked: gem-local source create/, error.message)
    assert_equal %(source "https://rubygems.org"\n), File.read(gemfile)
  end

  def test_a_second_apply_changes_nothing_and_an_added_engine_joins_its_repository
    first = apply("git", %w[support iam])
    assert_equal first, apply("git", %w[support iam])
    apply("git", %w[support iam dev])
    deps = bundled
    assert_equal deps["partitia-support"].source, deps["partitia-dev"].source
  end

  def test_gemstash_is_the_default_and_its_url_a_setting
    assert_includes apply(nil, %w[support dev]), %(source "http://localhost:9292/private" do\n  gem "partitia-support", "~> 0.2.0"\n)
    assert_equal %i[development test], bundled["partitia-dev"].groups
  end

  def test_another_gem_server
    ENV["CNFS_GEMS_URL"] = "https://gems.example.com/"
    apply("gemstash", %w[iam])
    assert_equal ["https://gems.example.com/private/"], bundled["partitia-iam"].source.remotes.map(&:to_s)
  end

  def test_local_names_gem_local_s_links_without_a_path_into_a_home
    apply("local", %w[support])
    text = apply("local", %w[support iam])
    assert_equal 1, text.scan("partitia_gems =").size
    refute_includes text, @tmp
    assert_equal File.join(@gems, "partitia-iam"), bundled["partitia-iam"].source.path.to_s
  end

  def test_an_unknown_source_is_refused
    error = assert_raises(Thor::Error) { apply("svn", %w[support]) }
    assert_match(/gemstash, git or local, not svn/, error.message)
  end

  def test_the_repository_of_a_source_code_uri
    require File.join(CONFIG, "rails/catalog")
    { "#{PARTITIA}/tree/main/iam" => PARTITIA, "#{PARTITIA}/" => PARTITIA, PARTITIA => PARTITIA,
      "https://gitlab.com/a/b/-/tree/main/c" => "https://gitlab.com/a/b",
      "http://github.com/a/b" => nil, "https://me:key@example.com/a" => nil, "" => nil, nil => nil }.each do |uri, repository|
      repository.nil? ? assert_nil(CnfsCatalog.repository(uri)) : assert_equal(repository, CnfsCatalog.repository(uri))
    end
  end
end
