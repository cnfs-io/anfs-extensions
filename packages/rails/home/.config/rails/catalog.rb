# frozen_string_literal: true

# catalog.rb: the engine catalog and the recipe resolver (partitia ROADMAP D6.5, ARCHITECTURE §9).
#
# Every engine says in its gemspec metadata what an app needs to know to compose it:
#
#   partitia.requires       engines it needs in the app, by gem name (bundled and installed with it)
#   partitia.tenancy        the apps it fits: single, multi or any (required: the catalog entry)
#   partitia.tables         where its tables go in a multi-tenant app: tenant, global, or none
#   partitia.provides       capability tags, free-form (tenanted's "tenancy" is the one read here)
#   partitia.install_after  engines whose installer runs before its own when both are in the app
#   partitia.groups         Bundler groups for its Gemfile line (dev: development test)
#   partitia.notes          one line a person or the recipe builder should read before choosing it
#
# The pcm services an app runs in development are the app's, not an engine's (cli D5): its
# <name>.yml's services:, which cnfs new writes.
#
# Lists are space-separated; a missing key is none. The installer is <prefix>:<dir>:install when
# the gem has lib/generators/<prefix>/<dir>/install/install_generator.rb.
#
# The catalog is every gem-local-linked gem of the engine families (partitia-*, appwork-*). A
# recipe names the engines asked for; `resolve` adds what they require (transitively), checks
# tenancy and orders the installers (topologically: after install_after, and after what it
# requires unless that one installs after it; ties in the recipe's order). Plain Ruby, no Rails: the partitia template requires it, and `cnfs engine list`
# runs it as a command:
#
#   ruby catalog.rb list                              rows for anfs_table (fields joined by 0x1f)
#   ruby catalog.rb resolve [--tenancy T] <engine>... the resolution as JSON
#
# It reads RUBY_LOCAL_GEMS_HOME (gem-local's home, default ~/.local/share/gems).

require "json"
require "rubygems"

module CnfsCatalog
  FAMILIES = %w[partitia appwork].freeze
  TENANCIES = %w[single multi any].freeze
  TABLES = %w[tenant global none].freeze
  LISTS = %w[requires provides install_after groups].freeze

  class Error < StandardError; end

  Engine = Struct.new(:name, :prefix, :short, :dir, :version, :tenancy, :tables, :requires, :provides,
                      :install_after, :groups, :notes, :installer, :repository, :unreleased, keyword_init: true) do
    def catalogued? = !tenancy.nil?
    def to_s = name
  end

  module_function

  def gems_home
    ENV.fetch("RUBY_LOCAL_GEMS_HOME") do
      File.join(ENV.fetch("XDG_DATA_HOME") { File.join(Dir.home, ".local/share") }, "gems")
    end
  end

  # An Engine from a loaded gemspec in dir
  def engine(spec, dir)
    meta = spec.metadata
    list = ->(key) { meta["partitia.#{key}"].to_s.split }
    prefix, short = spec.name.split("-", 2)
    generator = File.join(dir, "lib/generators", prefix, short.to_s, "install/install_generator.rb")
    Engine.new(
      name: spec.name, prefix: prefix, short: short, dir: dir, version: spec.version.to_s,
      tenancy: meta["partitia.tenancy"]&.strip, tables: list.call("tables"),
      requires: list.call("requires"), provides: list.call("provides"),
      install_after: list.call("install_after"), groups: list.call("groups"),
      notes: meta["partitia.notes"].to_s.strip,
      installer: File.file?(generator) ? "#{prefix}:#{short}:install" : nil,
      repository: repository(meta["source_code_uri"]),
      # The gems it needs at a version not released yet (anfs-sdk ~> 0.52.0.dev), as
      # Gem::Dependency: checkouts only
      unreleased: spec.runtime_dependencies.select(&:prerelease?)
    )
  end

  # The repository a gemspec's source_code_uri is in (.../tree/main/iam names a directory of it);
  # nil when it is not https, which is the only way in that asks nobody for a key
  def repository(uri)
    uri = uri.to_s.strip.sub(%r{/(-/)?(tree|blob)/.*\z}, "").chomp("/")
    uri if uri.match?(%r{\Ahttps://[^/@\s"#\\]+/[^\s"#\\]+\z})
  end

  # The gem gem-local links as <home>/<name>, engine or not; nil when it is not linked
  def linked(name, home = gems_home)
    dir = File.join(home, name)
    file = File.join(dir, "#{name}.gemspec")
    spec = Gem::Specification.load(file) if File.file?(file)
    engine(spec, File.realpath(dir)) if spec
  end

  # Every linked engine of the families: <home>/<gem>/<gem>.gemspec
  def load(home = gems_home)
    names = Dir[File.join(home, "*", "*.gemspec")].sort.map { |file| File.basename(File.dirname(file)) }.uniq
    Catalog.new(names.select { |name| FAMILIES.include?(name.split("-", 2).first) }.filter_map { |name| linked(name, home) })
  end

  # The linked gems the engines need at a version not released yet, and those these need in turn,
  # without the engines themselves: partitia-anfs's anfs-sdk and anfs-model. An app that takes the
  # engines from gem-local's checkouts must take these from there too: no gem server has them
  def unreleased_gems(engines, home = gems_home)
    found = {}
    queue = engines.dup
    while (gem = queue.shift)
      gem.unreleased.each do |dep|
        next if found.key?(dep.name) || engines.any? { |e| e.name == dep.name }

        found[dep.name] = linked(dep.name, home) or
          raise Error, "#{gem.name} needs #{dep.name} (#{dep.requirement}), which is not released and not linked: " \
                       "gem-local source create <the repo #{dep.name} is in>, then gem-local build"
        queue << found[dep.name]
      end
    end
    found.values
  end

  class Catalog
    attr_reader :engines

    def initialize(engines)
      @engines = engines.to_h { |e| [e.name, e] }
    end

    def names = engines.keys

    # By gem name (appwork-okf), or by its short name (okf) when only one family has it
    def fetch(ref)
      ref = ref.to_s
      return engines[ref] if engines.key?(ref)

      hits = engines.values.select { |e| e.short == ref }
      raise Error, "#{ref} is in more than one family (#{hits.join(', ')}): name the gem" if hits.size > 1
      return hits.first if hits.any?

      raise Error, "no such engine: #{ref} (linked: #{names.join(', ')}; gem-local build links more)"
    end

    # What is wrong with an engine's catalog entry, for `cnfs engine list`
    def problems(engine)
      return ["no partitia.tenancy in its gemspec: not in the catalog"] unless engine.catalogued?

      out = []
      out << "partitia.tenancy is #{engine.tenancy}, not #{TENANCIES.join(', ')}" unless TENANCIES.include?(engine.tenancy)
      bad = engine.tables - TABLES
      out << "partitia.tables has #{bad.join(', ')} (#{TABLES.join(', ')})" if bad.any?
      (engine.requires - names).each { |r| out << "requires #{r}, which is not linked" }
      (engine.install_after - names).each { |r| out << "install_after names #{r}, which is not linked" }
      out
    end

    Resolution = Struct.new(:engines, :order, :tenancy, :reasons, keyword_init: true) do
      def include?(name) = engines.any? { |e| e.name == name || e.short == name }
      def installers = order.filter_map(&:installer)
      def added = engines.reject { |e| reasons[e.name] == "asked" }
    end

    # The recipe's engines (asked), plus what they require, in Gemfile order (asked first);
    # `order` is the install order. tenancy: the recipe's (single, multi), else inferred: multi
    # when an engine needs it.
    def resolve(asked, tenancy: nil)
      tenancy = tenancy.to_s.strip
      tenancy = nil if tenancy.empty?
      raise Error, "tenancy is #{tenancy}: a recipe's is single or multi" if tenancy && !%w[single multi].include?(tenancy)

      list = []
      reasons = {}
      add = lambda do |engine, reason|
        next if list.include?(engine)

        raise Error, "#{engine.name} is not in the catalog (no partitia.tenancy in its gemspec)" unless engine.catalogued?

        list << engine
        reasons[engine.name] = reason
      end
      Array(asked).each { |ref| add.call(fetch(ref), "asked") }
      raise Error, "the recipe asks for no engines" if list.empty?

      if tenancy == "multi" && list.none? { |e| e.provides.include?("tenancy") }
        providers = engines.values.select { |e| e.provides.include?("tenancy") }
        raise Error, "tenancy: multi, and no linked engine provides tenancy" if providers.empty?
        raise Error, "tenancy: multi: name the engine that provides it (#{providers.join(', ')})" if providers.size > 1

        add.call(providers.first, "tenancy: multi")
      end

      # Requirements, transitively, breadth first
      queue = list.dup
      while (engine = queue.shift)
        engine.requires.each do |ref|
          dep = engines[ref] or raise Error, "#{engine.name} requires #{ref}, which is not linked (gem-local build)"
          next if list.include?(dep)

          add.call(dep, "required by #{engine.name}")
          queue << dep
        end
      end

      app = tenancy || (list.any? { |e| e.tenancy == "multi" } ? "multi" : "single")
      wrong = list.select { |e| e.tenancy != "any" && e.tenancy != app }
      if wrong.any?
        raise Error, "a #{app}-tenant app can't have #{wrong.map { |e| "#{e.name} (#{e.tenancy}-tenant only)" }.join(', ')}"
      end
      if app == "multi" && list.none? { |e| e.provides.include?("tenancy") }
        raise Error, "a multi-tenant app needs an engine that provides tenancy (partitia-tenanted)"
      end

      Resolution.new(engines: list, order: install_order(list), tenancy: app, reasons: reasons)
    end

    # Topological, ties in the list's order. An engine installs after its install_after and after
    # what it requires, unless the required engine says it installs after this one (install_after
    # wins: tenanted requires support, and support installs after tenanted)
    def install_order(list)
      before = list.to_h do |e|
        required = e.requires.filter_map { |n| engines[n] }.reject { |d| d.install_after.include?(e.name) }
        [e, (e.install_after.filter_map { |n| engines[n] } + required).uniq.select { |d| list.include?(d) }]
      end
      done = []
      remaining = list.dup
      until remaining.empty?
        ready = remaining.find { |e| (before[e] - done).empty? }
        raise Error, "the install order has a cycle: #{cycle(remaining, before).join(' -> ')}" unless ready

        done << ready
        remaining.delete(ready)
      end
      done
    end

    private

    # One cycle among engines none of which can go first: follow "runs after" until a repeat
    def cycle(remaining, before)
      path = [remaining.first]
      loop do
        nxt = (before[path.last] & remaining).first
        if (i = path.index(nxt))
          return (path[i..] + [nxt]).map(&:name)
        end

        path << nxt
      end
    end
  end

  # --- the command ------------------------------------------------------------------------------

  US = "\x1f"

  def main(argv)
    cmd = argv.shift
    case cmd
    when "list"
      catalog = load
      catalog.engines.each_value do |e|
        problems = catalog.problems(e)
        status = if !e.catalogued? then "uncatalogued"
                 elsif problems.any? then "invalid"
                 else "ok"
                 end
        notes = problems.any? ? problems.join("; ") : e.notes
        puts [e.name, status, e.tenancy, e.tables.join(" "), e.requires.join(" "), e.install_after.join(" "),
              e.provides.join(" "), e.installer, notes, e.dir].map(&:to_s).join(US)
      end
    when "resolve"
      tenancy = nil
      if (i = argv.index("--tenancy"))
        tenancy = argv[i + 1]
        argv.slice!(i, 2)
      end
      r = load.resolve(argv, tenancy: tenancy)
      puts JSON.pretty_generate(
        tenancy: r.tenancy,
        engines: r.engines.map { |e| { engine: e.name, reason: r.reasons[e.name] } },
        install_order: r.order.map(&:name),
        installers: r.installers
      )
    else
      warn "usage: catalog.rb list | resolve [--tenancy single|multi] <engine>..."
      return 64
    end
    0
  rescue Error => e
    warn "catalog: #{e.message}"
    1
  end
end

exit(CnfsCatalog.main(ARGV.dup)) if $PROGRAM_NAME == __FILE__
