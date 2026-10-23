# frozen_string_literal: true

# The engine catalog and recipe resolver (home/.config/rails/catalog.rb), offline: a temp
# gem-local home of made-up engines. Run by cnfs.bats; alone: ruby packages/rails/tests/catalog_test.rb

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"

CATALOG = File.expand_path("../home/.config/rails/catalog.rb", __dir__)
require CATALOG

class CatalogTest < Minitest::Test
  # name => metadata (without the partitia. prefix); installer: true writes its generator
  ENGINES = {
    "partitia-support" => { "tenancy" => "any", "install_after" => "partitia-tenanted", installer: true },
    "partitia-dev" => { "tenancy" => "any", "groups" => "development test" },
    "partitia-telemetry" => { "tenancy" => "any", "requires" => "partitia-support", installer: true },
    "partitia-tenanted" => { "tenancy" => "multi", "requires" => "partitia-support", "provides" => "tenancy",
                             "tables" => "global", installer: true },
    "partitia-iam" => { "tenancy" => "any", "requires" => "partitia-support", "tables" => "tenant", installer: true },
    "partitia-cognito" => { "tenancy" => "any", "requires" => "partitia-support", "install_after" => "partitia-iam",
                            installer: true },
    "partitia-ui" => { "tenancy" => "any", "requires" => "partitia-support", installer: true },
    "appwork-okf" => { "tenancy" => "any", "requires" => "partitia-support", installer: true },
    "appwork-chorus" => { "tenancy" => "any", "requires" => "partitia-support appwork-okf", installer: true },
    "appwork-gtd" => { "tenancy" => "any", "requires" => "partitia-support appwork-okf partitia-ui", installer: true },
    "appwork-manager" => { "tenancy" => "any", "requires" => "appwork-okf appwork-chorus", installer: true },
    "appwork-solo" => { "tenancy" => "single", installer: true },
    "appwork-loose" => {}, # no catalog entry
    "other-thing" => { "tenancy" => "any" } # not an engine family: not in the catalog
  }.freeze

  def setup
    @home = Dir.mktmpdir("catalog")
    ENGINES.each { |name, meta| gem!(name, meta) }
  end

  def teardown = FileUtils.rm_rf(@home)

  def gem!(name, meta)
    meta = meta.dup
    installer = meta.delete(:installer)
    dir = File.join(@home, "src", name)
    FileUtils.mkdir_p(dir)
    lines = meta.map { |k, v| %(  s.metadata["partitia.#{k}"] = #{v.inspect}) }
    File.write(File.join(dir, "#{name}.gemspec"), <<~RUBY)
      Gem::Specification.new do |s|
        s.name = #{name.inspect}
        s.version = "0.1.0"
        s.summary = "test"
        s.authors = ["test"]
      #{lines.join("\n")}
      end
    RUBY
    if installer
      prefix, short = name.split("-", 2)
      gen = File.join(dir, "lib/generators", prefix, short, "install")
      FileUtils.mkdir_p(gen)
      File.write(File.join(gen, "install_generator.rb"), "")
    end
    # gem-local links each gem by name
    File.symlink(dir, File.join(@home, name))
  end

  def catalog = CnfsCatalog.load(@home)
  def names(engines) = engines.map(&:name)

  def test_loads_the_families_linked_gems_only
    assert_includes catalog.names, "appwork-loose"
    refute_includes catalog.names, "other-thing"
    assert_equal "partitia:iam:install", catalog.fetch("iam").installer
    assert_nil catalog.fetch("dev").installer
    assert_equal %w[development test], catalog.fetch("dev").groups
  end

  def test_engines_by_gem_or_short_name
    assert_equal "appwork-okf", catalog.fetch("okf").name
    assert_equal "appwork-okf", catalog.fetch("appwork-okf").name
    e = assert_raises(CnfsCatalog::Error) { catalog.fetch("nope") }
    assert_match(/no such engine: nope/, e.message)
    gem!("appwork-iam", { "tenancy" => "any" })
    e = assert_raises(CnfsCatalog::Error) { catalog.fetch("iam") }
    assert_match(/more than one family .*appwork-iam.*partitia-iam/, e.message)
  end

  # The shipped single and multi recipes name every engine: nothing added, D3's order
  def test_single_and_multi_resolve_as_before
    r = catalog.resolve(%w[support dev telemetry iam cognito])
    assert_equal "single", r.tenancy
    assert_empty r.added
    assert_equal %w[partitia-support partitia-dev partitia-telemetry partitia-iam partitia-cognito], names(r.order)
    r = catalog.resolve(%w[tenanted support dev telemetry iam cognito])
    assert_equal "multi", r.tenancy
    assert_equal %w[partitia:tenanted:install partitia:support:install partitia:telemetry:install
                    partitia:iam:install partitia:cognito:install], r.installers
  end

  def test_requirements_are_added_transitively_after_what_was_asked
    r = catalog.resolve(%w[manager])
    assert_equal %w[appwork-manager appwork-okf appwork-chorus partitia-support], names(r.engines)
    assert_equal "required by appwork-manager", r.reasons["appwork-okf"]
    assert_equal "required by appwork-okf", r.reasons["partitia-support"]
    # Requirements install first
    assert_equal %w[partitia-support appwork-okf appwork-chorus appwork-manager], names(r.order)
  end

  def test_install_after_wins_over_requires_and_orders_tenanted_first
    r = catalog.resolve(%w[support iam tenanted])
    assert_equal %w[partitia-tenanted partitia-support partitia-iam], names(r.order)
    # cognito installs after iam whatever the recipe's order
    r = catalog.resolve(%w[cognito iam])
    assert_equal %w[partitia-support partitia-iam partitia-cognito], names(r.order)
  end

  def test_tenancy
    assert_equal "multi", catalog.resolve(%w[tenanted iam]).tenancy
    # tenancy: multi brings the engine that provides it
    r = catalog.resolve(%w[iam], tenancy: "multi")
    assert_equal "tenancy: multi", r.reasons["partitia-tenanted"]
    assert_equal "partitia-tenanted", r.order.first.name
    e = assert_raises(CnfsCatalog::Error) { catalog.resolve(%w[tenanted iam], tenancy: "single") }
    assert_match(/single-tenant app can't have partitia-tenanted \(multi-tenant only\)/, e.message)
    e = assert_raises(CnfsCatalog::Error) { catalog.resolve(%w[solo iam], tenancy: "multi") }
    assert_match(/multi-tenant app can't have appwork-solo \(single-tenant only\)/, e.message)
    assert_equal "single", catalog.resolve(%w[solo]).tenancy
    assert_raises(CnfsCatalog::Error) { catalog.resolve(%w[iam], tenancy: "both") }
  end

  def test_a_cycle_fails_clearly
    gem!("appwork-ping", { "tenancy" => "any", "install_after" => "appwork-pong" })
    gem!("appwork-pong", { "tenancy" => "any", "install_after" => "appwork-ping" })
    e = assert_raises(CnfsCatalog::Error) { catalog.resolve(%w[ping pong]) }
    assert_match(/install order has a cycle: appwork-ping -> appwork-pong -> appwork-ping/, e.message)
  end

  def test_uncatalogued_and_unlinked_requirements_fail
    e = assert_raises(CnfsCatalog::Error) { catalog.resolve(%w[loose]) }
    assert_match(/appwork-loose is not in the catalog/, e.message)
    gem!("appwork-needy", { "tenancy" => "any", "requires" => "appwork-ghost" })
    e = assert_raises(CnfsCatalog::Error) { catalog.resolve(%w[needy]) }
    assert_match(/appwork-needy requires appwork-ghost, which is not linked/, e.message)
    assert_equal ["requires appwork-ghost, which is not linked"], catalog.problems(catalog.fetch("needy"))
    assert_raises(CnfsCatalog::Error) { catalog.resolve([]) }
  end

  def test_the_command
    env = { "RUBY_LOCAL_GEMS_HOME" => @home }
    out, status = Open3.capture2(env, "ruby", CATALOG, "list")
    assert status.success?
    rows = out.lines.to_h { |l| f = l.chomp.split("\x1f", -1); [f[0], f] }
    assert_equal ["ok", "any", ""], rows["partitia-support"][1..3]
    assert_equal "uncatalogued", rows["appwork-loose"][1]
    assert_equal "partitia-support appwork-okf partitia-ui", rows["appwork-gtd"][4]
    out, status = Open3.capture2(env, "ruby", CATALOG, "resolve", "--tenancy", "multi", "okf")
    assert status.success?
    assert_equal %w[partitia-tenanted partitia-support appwork-okf], JSON.parse(out)["install_order"]
    _, err, status = Open3.capture3(env, "ruby", CATALOG, "resolve", "nope")
    assert_equal 1, status.exitstatus
    assert_match(/catalog: no such engine: nope/, err)
  end
end
