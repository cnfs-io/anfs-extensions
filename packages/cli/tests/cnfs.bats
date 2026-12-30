#!/usr/bin/env bats
# cnfs — offline: a temp HOME, and `rails`, `tail` and an app's bin/dev are stubs that
# record how they were run.
#
#   bats packages/cli/tests/cnfs.bats

bats_require_minimum_version 1.5.0
unset ANFS_JOB _ANFS_JOB_SAID  # a person's ANFS_JOB never reaches a test (lib/anfs/job.sh)
# Events go to the temp HOME's log: never a run's spool, never a space of this machine's
unset ANFS_EVENT_SPOOL_DIR ANFS_SPACE ANFS_STATE_HOME ANFS_EVENT_LOG

setup() {
  CNFS="$BATS_TEST_DIRNAME/../home/.local/bin/cnfs"
  SH="$BATS_TEST_DIRNAME/../home/.config/sh/20-tools/cnfs.sh"
  # anfs's libraries: ANFS_TEST_LIB's, else ANFS_LIB's, else beside the anfs on PATH (its links
  # followed), else the old ~/.local/lib/anfs; linked into the temp HOME's old path
  local lib="${ANFS_TEST_LIB:-${ANFS_LIB:-}}" a
  if [[ -z "$lib" ]] && a=$(command -v anfs); then
    while [[ ! -f "${a%/*/*}/lib/anfs/paths.sh" && -L "$a" ]]; do
      local l; l=$(readlink "$a"); case $l in /*) a=$l ;; *) a=${a%/*}/$l ;; esac
    done
    lib=${a%/*/*}/lib/anfs
  fi
  [[ -f "${lib:-}/paths.sh" ]] || lib=$HOME/.local/lib/anfs
  [[ -f "$lib/bash.sh" && -f "$lib/table.sh" ]] || skip "anfs's libraries are not installed at $lib"
  mkdir -p "$BATS_TEST_TMPDIR/home/.local/lib" "$BATS_TEST_TMPDIR/bin"
  ln -s "$(cd "$lib" && pwd -P)" "$BATS_TEST_TMPDIR/home/.local/lib/anfs"
  # Canonical, so the paths cnfs resolves compare equal (/var is a symlink on macOS)
  HOME=$(cd "$BATS_TEST_TMPDIR/home" && pwd -P)
  XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  XDG_STATE_HOME="$HOME/.local/state" XDG_CACHE_HOME="$HOME/.cache"
  unset CNFS_APPS_HOME CNFS_RECIPES_PATH CNFS_BIND CNFS_HOST CNFS_IP_DNS CNFS_PORT CNFS_CD_FILE ANFS_DEBUG ANFS_JSON
  unset CNFS_GEMS_URL CNFS_GEMS_TIMEOUT CNFS_RELEASE_AUDIT RUBY_LOCAL_GEMS_HOME CNFS_SHOWCASE CNFS_RUBY CNFS_UP_TIMEOUT CNFS_SECRETS_STORE CNFS_FNOX_PROVIDER CNFS_SMOKE_TIMEOUT CNFS_LOGIN_USER CNFS_LOGIN_PASSWORD ANFS_PCM_CONFIG_HOME
  unset ANFS_CNFS_CONFIG_HOME ANFS_CNFS_DATA_HOME ANFS_CNFS_STATE_HOME ANFS_CNFS_CACHE_HOME
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  export ANFS_LOG=off _ANFS_TABLE=tsv
  # new's engines from gem-local's checkouts: no gem server to start (one test sets gemstash)
  export CNFS_GEM_SOURCE=local
  CALLS="$BATS_TEST_TMPDIR/calls"
  export CALLS
  stub rails <<'EOF'
echo "rails $*${CNFS_RECIPE:+ (recipe $CNFS_RECIPE)}" >> "$CALLS"
# rails new NAME / rails plugin new ... NAME: make what it would
if [[ "$1" == new ]]; then mkdir -p "$2/config" && touch "$2/config/application.rb"; fi
if [[ "$1" == plugin ]]; then mkdir -p "${@: -1}"; fi
EOF
  stub tail <<'EOF'
echo "tail $*" >> "$CALLS"
EOF
  rpc_stub
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  TEMPLATES="$XDG_CONFIG_HOME/rails"
  mkdir -p "$TEMPLATES/templates" "$HOME/apps"
  touch "$TEMPLATES/railsrc" "$TEMPLATES/main.rb" "$TEMPLATES/templates/"{dev,ui,_partial}.rb
  cd "$HOME"
}

stub() {
  { echo '#!/usr/bin/env bash'
    # pcm is called over anfs rpc, never as a command (cnfs-2r0u)
    [[ "$1" != pcm ]] || echo '[[ -n "${FAKE_RPC:-}" ]] || { echo "pcm run directly: $*" | tee -a "$CALLS" >&2; exit 98; }'
    cat; } > "$BATS_TEST_TMPDIR/bin/$1"
  chmod +x "$BATS_TEST_TMPDIR/bin/$1"
}

# anfs rpc over the test's pcm stub, run as `pcm <verb> <container> [--as NAME] <settings>...` or
# `pcm exec [-s NAME] <container> -- <cmd>...`, a run's settings in its environment. It holds a request to what rpc.discover says of
# pcm's methods (2026-12-30): its params and its grant. Requests go to $CALLS.rpc, "<grant> <request>".
# RPC_ANSWER is answered instead, as given (empty: nothing).
rpc_stub() {
  cat > "$BATS_TEST_TMPDIR/bin/anfs" <<'EOF'
#!/usr/bin/env ruby
require "json"
require "open3"
ARGV.shift == "rpc" or abort("anfs: only rpc is stubbed")
grant = ARGV[0] == "--grant" ? ARGV[1] : "read"
METHODS = {
  "up" => %w[write dry_run yes container passthrough streaming rpc_timeout],
  "down" => %w[write force dry_run yes container passthrough streaming rpc_timeout],
  "bind" => %w[write as dry_run yes container setting streaming rpc_timeout],
  "unbind" => %w[write as dry_run yes container setting streaming rpc_timeout],
  "exec" => %w[write user service yes container cmd passthrough streaming rpc_timeout],
  "run" => %w[write keep user setting service yes container cmd passthrough streaming rpc_timeout],
  "list" => %w[read all container status columns sort pattern streaming rpc_timeout]
}
$stdin.each_line do |line|
  File.write("#{ENV["CALLS"]}.rpc", "#{grant} #{line}", mode: "a")
  if ENV.key?("RPC_ANSWER") then print ENV["RPC_ANSWER"]; next end
  q = JSON.parse(line)
  answer = ->(h) { puts JSON.generate({ jsonrpc: "2.0", id: q["id"] }.merge(h)) }
  error = ->(code, message, data = nil) { answer.({ error: { code: code, message: message, data: data }.compact }) }
  output = ->(h) { puts JSON.generate(jsonrpc: "2.0", method: "call.output", params: { id: q["id"] }.merge(h)) }
  verb = q["method"][/\Apcm\.container\.(\w+)\z/, 1]
  needs, *allowed = METHODS[verb]
  next error.(-32601, "no method #{q["method"]}") unless needs
  p = q["params"]
  bad = p.keys - allowed
  next error.(-32602, "unknown param '#{bad.first}'") if bad.any?
  next error.(-32002, "refused: a write method (#{verb}) under the read grant") if needs == "write" && grant != "write"
  argv = case verb
  when "exec" then [ "exec", *(p["service"] && [ "-s", p["service"] ]), p["container"], "--", *p["cmd"] ]
  when "list" then %w[ls --json]
  when "run" then [ "run", p["container"], "--", *p["cmd"] ]
  else [ verb, p["container"], *(p["as"] && [ "--as", p["as"] ]), *p["setting"] ]
  end
  next error.(-32602, "rpc_timeout is seconds, a whole number above 0") unless p.fetch("rpc_timeout", 1).then { |t| t.is_a?(Integer) && t > 0 }
  env = verb == "run" ? p["setting"].to_h { |x| x.split("=", 2) } : {}
  out, err, st = Open3.capture3(env.merge("FAKE_RPC" => "1"), "pcm", *argv, stdin_data: "")
  # a refusal is the tool's own: its reason, field, code, next: and stderr
  data = { exit: st.exitstatus, command: [ "pcm", *argv ], stderr: err.chomp }
  reason = nil
  err.each_line(chomp: true) do |l|
    if l.start_with?("next: ") then data[:next] = l.delete_prefix("next: ")
    elsif l.start_with?("{") then JSON.parse(l).then { |h| reason = h["error"]; data.merge!(field: h["field"], code: h["code"]) }
    else reason ||= l unless l.empty?
    end
  end
  result = verb == "bind" && !out.empty? && { result: out.lines(chomp: true).to_h { |l| l.split("=", 2) } }
  if p["streaming"]
    err.each_line(chomp: true) { |l| output.({ stream: "stderr", out: l }) }
    if result then output.({ stream: "stdout", data: result })
    else out.each_line(chomp: true) { |l| output.({ stream: "stdout", out: l }) }
    end
    st.success? ? answer.({ result: { exit: 0 } }) : error.(st.exitstatus, reason || "exit #{st.exitstatus}", data)
  elsif !st.success? then error.(st.exitstatus, reason || "exit #{st.exitstatus}", data)
  elsif result then answer.({ result: [ { note: "bound" }, result ] })
  elsif verb == "list"
    rows = JSON.parse(out).select { |r| File.fnmatch(p["container"] || "*", r["container"]) }
    answer.({ result: p["columns"] ? rows.map { |r| r.slice(*p["columns"].split(",")) } : rows })
  else answer.({ result: out.chomp })
  end
end
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/anfs"
}

# An engine at $HOME/eng with a test/dummy app
engine() {
  mkdir -p "$HOME/eng/lib/eng" "$HOME/eng/test/dummy/config" "$HOME/eng/test/dummy/app/models"
  touch "$HOME/eng/test/dummy/config/application.rb"
}

@test "cnfs starts with the anfs on PATH, without ANFS_LIB" {
  local lib; lib=$(cd "$HOME/.local/lib/anfs" && pwd -P)
  rm "$HOME/.local/lib/anfs"
  mkdir -p "$BATS_TEST_TMPDIR/prefix/bin" "$BATS_TEST_TMPDIR/prefix/lib"
  ln -s "$lib" "$BATS_TEST_TMPDIR/prefix/lib/anfs"
  printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/prefix/bin/anfs"; chmod +x "$BATS_TEST_TMPDIR/prefix/bin/anfs"
  # ~/.local/bin/anfs a link, ~/.local/lib/anfs the tools' libraries only: not core's
  mkdir -p "$HOME/.local/bin" "$HOME/.local/lib/anfs/tools"
  ln -s "$BATS_TEST_TMPDIR/prefix/bin/anfs" "$HOME/.local/bin/anfs"
  run --separate-stderr env -u ANFS_LIB PATH="$HOME/.local/bin:$PATH" "$CNFS" --version
  [ "$status" -eq 0 ]
  [[ "$output" == "cnfs "* ]]
}

@test "help lists the commands, and an unknown one is a usage error" {
  run "$CNFS" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"An app, from new to signed in:"* ]]
  [[ "$output" == *"1. new "* && "$output" == *"2. up, "* && "$output" == *"4. smoke "* ]]
  [[ "$output" == *"Apps, engines, CI, releases, the gem server, settings:"* ]]
  [[ "$output" == *$'\n  engine '* && "$output" == *$'\n  template '* ]]
  [[ "$output" == *"services"* && "$output" == *"smoke"* ]]
  run "$CNFS" engine -h
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\n  new '* && "$output" == *$'\n  check '* ]]
  run "$CNFS" bogus
  [ "$status" -eq 64 ]
}

@test "help: a summary line, and no line past 80 nor the settings prose in the top help" {
  run "$CNFS" --help
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "Rails apps and engines on Partitia"* ]]
  [[ "$output" != *"CNFS_SMOKE_TIMEOUT"* ]]
  [ "${#lines[@]}" -le 80 ]
  local l
  for l in "${lines[@]}"; do [ "${#l}" -le 80 ]; done
  run "$CNFS" -h
  [ "${#lines[@]}" -le 40 ]
  run "$CNFS"
  [ "${#lines[@]}" -le 15 ]
}

@test "help topics lists the topics, and each prints" {
  run "$CNFS" help topics
  [ "$status" -eq 0 ]
  local t l list="$output"
  for t in getting-started recipes services tenants engines settings; do
    [[ "$list" == *"  $t "* ]]
    run "$CNFS" help "$t"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -gt 5 ]
    for l in "${lines[@]}"; do [ "${#l}" -le 80 ]; done
  done
  run "$CNFS" help settings
  [[ "$output" == *"CNFS_SMOKE_TIMEOUT"* && "$output" == *"cnfs config list"* ]]
  run "$CNFS" help getting-started
  [[ "$output" == *"1. cnfs new multi shop"* && "$output" == *"4. cnfs smoke"* ]]
}

@test "a command's --help shows its full description and examples; -h its summary" {
  run "$CNFS" services --help
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Bind the services in the app's cnfs/cnfs.yml, without serving" ]
  [[ "${output//$'\n'/ }" == *"Secrets go to CNFS_SECRETS_STORE"* ]]
  [[ "$output" == *"\$ cnfs services shop"* ]]
  run "$CNFS" new --help
  # the description is wrapped: as one line
  [[ "${output//$'\n'/ }" == *"a <name>.sh there runs instead of rails new"* ]]
  [[ "$output" == *"\$ cnfs new multi shop"* ]]
  run "$CNFS" services -h
  [ "$status" -eq 0 ]
  [[ "$output" != *"Secrets go to"* ]]
  [[ "$output" == *"(cnfs services --help)"* ]]
}

@test "template list is gone: completion names the templates, partials left out" {
  run "$CNFS" template list
  [ "$status" -eq 64 ]
  run "$CNFS" __complete template apply ""
  [[ "$output" == *dev* && "$output" == *ui* && "$output" != *partial* ]]
  run "$CNFS" template apply nope
  [[ "$output" == *"no template nope (there are: dev ui)"* ]]
}

@test "new runs rails new in CNFS_APPS_HOME with the options passed on" {
  export CNFS_APPS_HOME="$HOME/apps"
  run "$CNFS" new demo --css=tailwind
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new demo --css=tailwind" ]
  [ -f "$HOME/apps/demo/config/application.rb" ]
}

@test "new names the recipe beside the app" {
  echo "config: {}" > "$HOME/apps/single.yml"
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" new single
  [ "$status" -eq 0 ]
  [[ "$output" == *"Recipe: ~/apps/single.yml"* ]]
}

@test "new <recipe> <name> takes the recipe from CNFS_APPS_HOME, else the shipped ones" {
  export CNFS_APPS_HOME="$HOME/apps"
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/single.yml"
  echo "templates: {}" > "$TEMPLATES/recipes/multi.yml"
  run "$CNFS" new single demo --skip-kamal
  [ "$status" -eq 0 ]
  [[ "$output" == *"Recipe: ~/.config/rails/recipes/single.yml"* ]]
  [ "$(cat "$CALLS")" = "rails new demo --skip-kamal (recipe $TEMPLATES/recipes/single.yml)" ]
  # One in the apps dir wins over the shipped one
  echo "templates: {}" > "$HOME/apps/multi.yml"
  : > "$CALLS"
  run "$CNFS" new multi other
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new other (recipe $HOME/apps/multi.yml)" ]
}

@test "new: one word is the name, and an option after it is not a recipe" {
  export CNFS_APPS_HOME="$HOME/apps"
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/single.yml"
  run "$CNFS" new single
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new single" ]
  : > "$CALLS"
  run "$CNFS" new demo --database sqlite3
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new demo --database sqlite3" ]
}

@test "new refuses a recipe that is not there, naming the ones that are" {
  export CNFS_APPS_HOME="$HOME/apps"
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/single.yml"
  echo "templates: {}" > "$HOME/apps/mine.yml"
  run "$CNFS" new nope demo
  [ "$status" -eq 64 ]
  [[ "$output" == *"no recipe nope (there are: mine single)"* ]]
  [ ! -e "$HOME/apps/demo" ]
  [ ! -s "$CALLS" ]
  run "$CNFS" new ../x demo
  [ "$status" -eq 64 ]
  run "$CNFS" __complete new ""
  [[ "$output" == *mine* && "$output" == *single* ]]
}

@test "new <recipe> passes the recipe to <name>.sh too" {
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/multi.yml"
  cat > "$HOME/apps/dust.sh" <<'EOF'
echo "script $CNFS_APP $CNFS_RECIPE" >> "$CALLS"
mkdir -p "$CNFS_APP"
EOF
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" new multi dust
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "script dust $TEMPLATES/recipes/multi.yml" ]
}

@test "new writes the app's cnfs/cnfs.yml services: from its Gemfile's engines, else the recipe's; one there stays" {
  export CNFS_APPS_HOME="$HOME/apps"
  stub rails <<'EOF'
mkdir -p "$2/config" && touch "$2/config/application.rb"
[[ -n "${NO_GEMS:-}" ]] || printf 'gem "partitia-support", path: "x"\ngem "partitia-signin"\n' > "$2/Gemfile"
EOF
  run --separate-stderr "$CNFS" new demo
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$HOME/apps/demo/cnfs/cnfs.yml")" = "---" ]
  [[ "$(sed -n 2p "$HOME/apps/demo/cnfs/cnfs.yml")" == "# What cnfs knows about this app."* ]]
  [ "$(sed -n '$p' "$HOME/apps/demo/cnfs/cnfs.yml")" = "services: [authentik, telemetry, glitchtip]" ]
  [[ "$stderr" == *"Services: authentik, telemetry, glitchtip (~/apps/demo/cnfs/cnfs.yml)"* ]]
  [ ! -e "$HOME/apps/demo.yml" ]
  # Made again: the person's list stays, also when rails new fails
  printf 'services: [authentik]\n' > "$HOME/apps/demo/cnfs/cnfs.yml"
  run "$CNFS" new -f demo
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/apps/demo/cnfs/cnfs.yml")" = "services: [authentik]" ]
  # The recipe's services: win
  printf 'templates: {}\nservices: [glitchtip]\n' > "$HOME/apps/r.yml"
  run "$CNFS" new r two
  [ "$status" -eq 0 ]
  [ "$(sed -n '$p' "$HOME/apps/two/cnfs/cnfs.yml")" = "services: [glitchtip]" ]
  # No engine that uses one: no yml
  NO_GEMS=1 run "$CNFS" new three
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/apps/three/cnfs/cnfs.yml" ]
  stub rails <<'EOF'
exit 3
EOF
  run "$CNFS" new -f demo
  [ "$status" -eq 3 ]
  [ "$(cat "$HOME/apps/demo/cnfs/cnfs.yml")" = "services: [authentik]" ]
}

@test "new -f refuses a recipe inside the app it would remove" {
  export CNFS_APPS_HOME="$HOME/apps"
  mkdir -p "$HOME/apps/demo/cnfs"
  echo "templates: {}" > "$HOME/apps/demo/cnfs/demo.yml"
  CNFS_RECIPES_PATH="$HOME/apps/demo/cnfs" run "$CNFS" new -f demo demo
  [ "$status" -eq 1 ]
  [[ "$output" == *"is inside ~/apps/demo, which -f removes"* ]]
  [ -f "$HOME/apps/demo/cnfs/demo.yml" ]
}

@test "new: CNFS_GEM_SOURCE gemstash (the default) starts the gem server for a recipe and tells the templates" {
  export CNFS_APPS_HOME="$HOME/apps"
  unset CNFS_GEM_SOURCE
  stub rails <<'EOF'
echo "rails $* source=$CNFS_GEM_SOURCE url=$CNFS_GEMS_URL" >> "$CALLS"
mkdir -p "$2/config" && touch "$2/config/application.rb"
EOF
  stub curl <<'EOF'
echo "curl ${*: -1}" >> "$CALLS"
[[ -n "${GEMS_UP:-}" ]]
EOF
  stub pcm <<'EOF'
echo "pcm $*" >> "$CALLS"
EOF
  echo "templates: {}" > "$HOME/apps/r.yml"
  # No recipe: no engines, no gem server
  run "$CNFS" new plain
  [ "$status" -eq 0 ]
  ! grep -q '^curl' "$CALLS"
  GEMS_UP=1 run "$CNFS" new r one
  [ "$status" -eq 0 ]
  grep -qx "curl http://localhost:9292/health" "$CALLS"
  ! grep -q '^pcm' "$CALLS"
  grep -qx "rails new one source=gemstash url=http://localhost:9292" "$CALLS"
  # Down: started (and here never answers)
  CNFS_GEMS_TIMEOUT=1 run "$CNFS" new r two
  [ "$status" -eq 1 ]
  grep -qx "pcm up cnfs/gemstash" "$CALLS"
  CNFS_GEM_SOURCE=svn run "$CNFS" new r three
  [ "$status" -eq 64 ]
  [[ "$output" == *"CNFS_GEM_SOURCE is gemstash, git or local, not 'svn'"* ]]
  # git: the templates are told, and no gem server is asked for
  : > "$CALLS"
  CNFS_GEM_SOURCE=git run "$CNFS" new r four
  [ "$status" -eq 0 ]
  ! grep -qE '^(curl|pcm)' "$CALLS"
  grep -q "^rails new four source=git " "$CALLS"
}

@test "new refuses an app that is there, and -f replaces it" {
  export CNFS_APPS_HOME="$HOME/apps"
  mkdir -p "$HOME/apps/demo"
  touch "$HOME/apps/demo/keep"
  run "$CNFS" new demo
  [ "$status" -eq 1 ]
  [[ "$output" == *"-f replaces it"* ]]
  [ -f "$HOME/apps/demo/keep" ]
  run "$CNFS" new demo -f
  [ "$status" -eq 0 ]
  [ ! -f "$HOME/apps/demo/keep" ]
}

@test "apps live in ~/.local/share/anfs/tools/cnfs/apps unless set, never the current dir" {
  mkdir -p "$HOME/pkg"
  touch "$HOME/pkg/package.yml" "$HOME/pkg/install.sh"
  cd "$HOME/pkg"
  run "$CNFS" ls
  [ "$status" -eq 0 ]
  [[ "$output" == *"no apps or recipes in ~/.local/share/anfs/tools/cnfs/apps"* ]]
  run "$CNFS" new demo
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/anfs/tools/cnfs/apps/demo/config/application.rb" ]
  [ ! -e "$HOME/pkg/demo" ]
  CNFS_APPS_HOME="$HOME/typo" run "$CNFS" ls
  [ "$status" -eq 1 ]
  [[ "$output" == *"CNFS_APPS_HOME is not a directory: ~/typo"* ]]
  [ ! -e "$HOME/typo" ]
}

@test "new runs <name>.sh instead of rails new, with CNFS_APP set" {
  cat > "$HOME/apps/dust.sh" <<'EOF'
echo "script $CNFS_APP $*" >> "$CALLS"
mkdir -p "$CNFS_APP"
EOF
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" new dust --flag
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "script dust --flag" ]
}

@test "new refuses a name that is not one, and fails when nothing was made" {
  run "$CNFS" new ../escape
  [ "$status" -eq 64 ]
  stub rails <<'EOF'
exit 0
EOF
  run "$CNFS" new ghost
  [ "$status" -eq 1 ]
  [[ "$output" == *"no app at ~/.local/share/anfs/tools/cnfs/apps/ghost afterwards"* ]]
}

# partitia-dev in the catalog, and a bundle that records the generator's run and makes the
# engine it names (a gemspec of the layer), and the lockfile
dev_generator() {
  mkdir -p "$HOME/src/dev/lib" "$HOME/gems"
  touch "$HOME/src/dev/partitia-dev.gemspec"
  ln -sfn "$HOME/src/dev" "$HOME/gems/partitia-dev"
  export RUBY_LOCAL_GEMS_HOME="$HOME/gems"
  stub bundle <<'EOF2'
if [[ $# -gt 6 ]]; then echo "bundle ${*: -6} in ${PWD##*/}" >> "$CALLS"; else echo "bundle $* in ${PWD##*/}" >> "$CALLS"; fi
if [[ "$1 $2" == "exec ruby" ]]; then
  root="${@: -6:1}" name="${@: -5:1}" layer="${@: -3:1}"
  mkdir -p "$root/$name" && touch "$root/$name/$layer-$name.gemspec"
fi
exit 0
EOF2
}

@test "engine new and new engine run partitia-dev's generator in the repo's root, then lock" {
  dev_generator
  mkdir -p "$HOME/repo/okf/lib"
  touch "$HOME/repo/okf/appwork-okf.gemspec"
  git -C "$HOME/repo" init -q
  cd "$HOME/repo/okf/lib"
  run --separate-stderr "$CNFS" engine new billing
  [ "$status" -eq 0 ]
  # The layer is the repo's gems' prefix
  [ "$(sed -n 1p "$CALLS")" = "bundle $HOME/repo billing --layer appwork --tenancy any in dev" ]
  grep -qx "bundle lock --local in billing" "$CALLS"
  grep -q "add-platform arm64-darwin x86_64-linux-gnu aarch64-linux-gnu in billing" "$CALLS"
  [[ "$output" == *"appwork-billing"*"created"*"~/repo/billing, locked"* ]]
  [ "${lines[-1]}" = "next: cnfs check billing" ]
  : > "$CALLS"
  run --separate-stderr "$CNFS" new engine audit --layer partitia --tenancy multi
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$CALLS")" = "bundle $HOME/repo audit --layer partitia --tenancy multi in dev" ]
  run "$CNFS" engine new billing
  [ "$status" -eq 1 ]
  [[ "$output" == *"~/repo/billing is already there"* ]]
  run "$CNFS" engine new Bad
  [ "$status" -eq 64 ]
  RUBY_LOCAL_GEMS_HOME="$HOME/none" run "$CNFS" engine new other
  [ "$status" -eq 69 ]
}

@test "the shell function cds into what new and engine new made, and not on failure" {
  CNFS_APPS_HOME="$HOME/apps" run bash -c "PATH='$(dirname "$CNFS"):$PATH'; anfs_complete() { :; }; source '$SH'; cnfs new demo >/dev/null && pwd"
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "$HOME/apps/demo" ]
  dev_generator
  run bash -c "PATH='$(dirname "$CNFS"):$PATH'; anfs_complete() { :; }; source '$SH'; cnfs engine new eng --layer appwork >/dev/null 2>&1 && pwd"
  [ "${lines[-1]}" = "$HOME/eng" ]
  CNFS_APPS_HOME="$HOME/apps" run bash -c "PATH='$(dirname "$CNFS"):$PATH'; anfs_complete() { :; }; source '$SH'; cnfs new demo >/dev/null 2>&1; pwd"
  [ "${lines[-1]}" = "$HOME" ]
}

@test "path toggles between an engine and its dummy, from anywhere in either" {
  engine
  cd "$HOME/eng/lib/eng"
  run "$CNFS" path
  [ "$output" = "$HOME/eng/test/dummy" ]
  cd "$HOME/eng/test/dummy/app/models"
  run "$CNFS" path
  [ "$output" = "$HOME/eng" ]
  cd "$HOME"
  run "$CNFS" path
  [ "$status" -eq 1 ]
}

@test "path <app> is an app in CNFS_APPS_HOME, and completes from there" {
  mkdir -p "$HOME/apps/demo/config" "$HOME/apps/notes"
  touch "$HOME/apps/demo/config/application.rb"
  export CNFS_APPS_HOME="$HOME/apps"
  run "$CNFS" path demo
  [ "$output" = "$HOME/apps/demo" ]
  run "$CNFS" path notes
  [ "$status" -eq 1 ]
  run "$CNFS" __complete path ""
  [[ "$output" == *demo* ]]
  [[ "$output" != *notes* ]]
}

@test "list shows apps and recipes not made yet; --json gives objects" {
  mkdir -p "$HOME/apps/demo/config" "$HOME/apps/single/config" "$HOME/apps/notes"
  touch "$HOME/apps/demo/config/application.rb" "$HOME/apps/single/config/application.rb"
  echo "config: {}" > "$HOME/apps/single.yml"
  echo "config: {}" > "$HOME/apps/multi.yml"
  touch "$HOME/apps/dust.sh"
  export CNFS_APPS_HOME="$HOME/apps"
  run "$CNFS" ls
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "demo"$'\t'"created"$'\t'"apps"$'\t'"-"$'\t'"~/apps/demo" ]
  [ "${lines[1]}" = "dust"$'\t'"not created"$'\t'"apps"$'\t'"~/apps/dust.sh"$'\t'"-" ]
  [ "${lines[2]}" = "multi"$'\t'"not created"$'\t'"apps"$'\t'"~/apps/multi.yml"$'\t'"-" ]
  [ "${lines[3]}" = "single"$'\t'"created"$'\t'"apps"$'\t'"~/apps/single.yml"$'\t'"~/apps/single" ]
  [ "${#lines[@]}" -eq 4 ]
  run env -u _ANFS_TABLE "$CNFS" list --json
  [[ "$output" == '[{"name":"demo","status":"created","layer":"apps","recipe":null,'* ]]
  CNFS_APPS_HOME="$HOME/apps/notes" run "$CNFS" list
  [[ "$output" == *"no apps or recipes in ~/apps/notes"* ]]
}

@test "list takes the list flags: patterns, --<key>, --sort, --columns; a status is coloured" {
  mkdir -p "$HOME/apps/demo/config" "$HOME/apps/single/config"
  touch "$HOME/apps/demo/config/application.rb" "$HOME/apps/single/config/application.rb"
  echo "config: {}" > "$HOME/apps/multi.yml"
  export CNFS_APPS_HOME="$HOME/apps"
  run "$CNFS" list 'd*' 'm*'
  [ "${#lines[@]}" -eq 2 ]
  [[ "${lines[0]}" == demo$'\t'* && "${lines[1]}" == multi$'\t'* ]]
  run "$CNFS" list --status=created --sort=-name --columns=name,path
  [ "$output" = "single"$'\t'"~/apps/single"$'\n'"demo"$'\t'"~/apps/demo" ]
  # Globs, a comma list of them; no NOT: a ^ is a character like any other (table.sh)
  run "$CNFS" list --status='not*'
  [ "$output" = "multi"$'\t'"not created"$'\t'"apps"$'\t'"~/apps/multi.yml"$'\t'"-" ]
  run "$CNFS" list --bogus=x
  [ "$status" -eq 64 ]
  _ANFS_TABLE=aligned CLICOLOR_FORCE=1 run "$CNFS" list demo
  [[ "$output" == *$'\e[32mcreated'* ]]
}

@test "every list declares its table; every summary is one line under 72 characters" {
  run "$CNFS" __tables
  [ "$status" -eq 0 ]
  local t
  for t in list "engine list" "engine check" services smoke ci test lint ps promote; do
    [[ "$output" == *"$t"$'\0'* ]] || { echo "no --table: $t"; return 1; }
  done
  # A summary's first line stands alone; its details come after a blank line
  local rec first rest n=0
  while IFS= read -r -d '' rec; do
    rec="${rec#*$'\t'}" first="${rec%%$'\n'*}" rest="${rec#"$first"}"
    [[ ${#first} -lt 72 && ( -z "$rest" || "$rest" == $'\n\n'* ) ]] || { echo "summary: $rec"; return 1; }
    n=$((n + 1))
  done < <("$CNFS" __summaries)
  [ "$n" -gt 15 ]
  run "$CNFS" --version
  [ "$status" -eq 0 ]
  [[ "$output" =~ [0-9]+\.[0-9]+\.[0-9]+ ]]
}

@test "list shows an app's own recipe, its cnfs/recipe.yml" {
  mkdir -p "$HOME/apps/one/config" "$HOME/apps/one/cnfs" "$HOME/apps/two/config"
  touch "$HOME/apps/one/config/application.rb" "$HOME/apps/two/config/application.rb"
  printf 'recipe: multi\ntemplates: {}\n' > "$HOME/apps/one/cnfs/recipe.yml"
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" ls
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "one"$'\t'"created"$'\t'"apps"$'\t'"~/apps/one/cnfs/recipe.yml"$'\t'"~/apps/one" ]
  [ "${lines[1]}" = "two"$'\t'"created"$'\t'"apps"$'\t'"-"$'\t'"~/apps/two" ]
}

# The shipped recipes over partitia.yml, merged as the templates merge them (lib.rb's config_x),
# for an app at ~/apps/app
recipe_config() {
  ruby -e 'require "active_support"; require "erb"; require "pathname"
    def destination_root = ARGV[1]
    def app_name = File.basename(ARGV[1])
    require ARGV[0] + "/lib"
    c = config_x
    puts "strict=#{c.strict?} templates=#{c.templates.reject { |_, v| v == false }.keys.sort.join(",")}"
    puts "engines=#{Array(c.templates.dig(:partitia, :engines)).join(",")}"
    puts "tenants=#{Array(c.templates.dig(:partitia, :tenants)).join(",")}"
    asks = (c.templates.dig(:dev, :gems) || {}).select { |_, g| [nil, :optional].include?(g[:install]) }.keys
    puts "dev asks=#{asks.join(",")}"' "$RAILS_SRC" "$HOME/apps/app"
}

@test "the single and multi recipes select the engines in D3's order with ui (D9), and answer every question" {
  RAILS_SRC="$BATS_TEST_DIRNAME/../../rails/home/.config/rails"
  ruby -e 'require "active_support"' 2>/dev/null || skip "no ruby with activesupport"
  mkdir -p "$HOME/apps/app/cnfs"
  cp "$RAILS_SRC/partitia.yml" "$TEMPLATES/partitia.yml"
  CNFS_RECIPE="$RAILS_SRC/recipes/single.yml" run recipe_config
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "strict=true templates=dev,partitia" ]
  [ "${lines[1]}" = "engines=support,dev,iam,signin,ui" ]
  [ "${lines[2]}" = "tenants=" ]
  [ "${lines[3]}" = "dev asks=" ]
  CNFS_RECIPE="$RAILS_SRC/recipes/multi.yml" run recipe_config
  [ "${lines[0]}" = "strict=true templates=dev,partitia" ]
  [ "${lines[1]}" = "engines=tenanted,support,dev,iam,signin,ui" ]
  [ "${lines[2]}" = "tenants=acme" ]
  [ "${lines[3]}" = "dev asks=" ]
  # The recipe named wins over the app's own (cnfs/recipe.yml); a <name>.yml beside the app is not read
  printf 'recipe: x\ntemplates:\n  partitia:\n    engines: [support]\n' > "$HOME/apps/app/cnfs/recipe.yml"
  CNFS_RECIPE="$RAILS_SRC/recipes/multi.yml" run recipe_config
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "engines=tenanted,support,dev,iam,signin,ui" ]
  CNFS_RECIPE="" run recipe_config
  [ "${lines[1]}" = "engines=support" ]
  printf 'templates:\n  partitia:\n    engines: [iam]\n' > "$HOME/apps/app.yml"
  CNFS_RECIPE="" run recipe_config
  [ "${lines[1]}" = "engines=support" ]
  # No recipe at all: no partitia template; the old ui template is gone (partitia-ui is an engine)
  rm "$HOME/apps/app.yml" "$HOME/apps/app/cnfs/recipe.yml"
  CNFS_RECIPE="" run recipe_config
  [ "${lines[0]}" = "strict=true templates=dev" ]
}

@test "server runs bin/dev with BINDING and PORT, from an engine's dummy" {
  engine
  mkdir -p "$HOME/eng/test/dummy/bin"
  cat > "$HOME/eng/test/dummy/bin/dev" <<'EOF'
#!/usr/bin/env bash
echo "bin/dev $PWD $BINDING $PORT" >> "$CALLS"
EOF
  chmod +x "$HOME/eng/test/dummy/bin/dev"
  cd "$HOME/eng"
  run "$CNFS" server 4123
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bin/dev $HOME/eng/test/dummy 0.0.0.0 4123" ]
  : > "$CALLS"
  CNFS_BIND=127.0.0.1 run "$CNFS" s 4124
  [ "$(cat "$CALLS")" = "bin/dev $HOME/eng/test/dummy 127.0.0.1 4124" ]
  # The URL it says is the browser's: CNFS_HOST
  CNFS_HOST=172.31.16.185 run "$CNFS" s 4124
  [[ "$output" == *"on http://172-31-16-185.sslip.io:4124 (bound to 0.0.0.0)"* ]]
}

@test "server without bin/dev runs rails server; outside an app it fails" {
  mkdir -p "$HOME/app/config"
  touch "$HOME/app/config/application.rb"
  cd "$HOME/app"
  run "$CNFS" server 4125
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails server -b 0.0.0.0 -p 4125" ]
  cd "$HOME"
  run "$CNFS" server 4125
  [ "$status" -eq 1 ]
  [[ "$output" == *"not in a Rails app or engine"* ]]
  cd "$HOME/app"
  run "$CNFS" server --port port
  [ "$status" -eq 64 ]
  run "$CNFS" server -p 3x
  [ "$status" -eq 64 ]
}

@test "log is gone (cnfs logs shows a server's output)" {
  engine
  cd "$HOME/eng"
  run "$CNFS" log
  [ "$status" -eq 64 ]
  [ ! -s "$CALLS" ]
}

# A git repo at $HOME/repo with a CI workflow like partitia's
ci_repo() {
  mkdir -p "$HOME/repo/.github/workflows" "$HOME/repo/one" "$HOME/repo/two"
  cat > "$HOME/repo/.github/workflows/ci.yml" <<'EOF'
env:
  RUBY_VERSION: ruby-4.0.7
jobs:
  lint:
    strategy:
      matrix:
        gem: [ one, two ]
EOF
  git -C "$HOME/repo" init -q
  git -C "$HOME/repo" -c user.email=t@t -c user.name=t add -A
  git -C "$HOME/repo" -c user.email=t@t -c user.name=t commit -qm init
  # pcm: records how it was run; prints $PCM_ROWS and exits $PCM_RC
  stub pcm <<'EOF'
echo "pcm $* src=$RUBY_CI_SRC tag=$RUBY_CI_TAG" >> "$CALLS"
[[ -n "${PCM_ROWS:-}" ]] && printf '%b' "$PCM_ROWS"
exit "${PCM_RC:-0}"
EOF
}

@test "ci runs the workflow's Ruby and gem matrix through pcm's ruby-ci, its progress apart from its rows" {
  ci_repo
  cd "$HOME/repo/one"
  PCM_ROWS='one\tpassed\t3 examples, 0 failures\tno offenses\ntwo\tpassed\t-\tno offenses\n' run --separate-stderr "$CNFS" ci
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "pcm run cnfs/ruby-ci -- ruby-ci one two src=$HOME/repo tag=4.0.7" ]
  [ "${lines[0]}" = "one"$'\t'"passed"$'\t'"3 examples, 0 failures"$'\t'"no offenses" ]
  [ "${lines[1]}" = "two"$'\t'"passed"$'\t'"-"$'\t'"no offenses" ]
  [[ "$stderr" == *"Ruby 4.0.7: one two"* ]]
  [ "${#lines[@]}" -eq 2 ]
  run --separate-stderr env -u _ANFS_TABLE PCM_ROWS='one\tpassed\t-\tno offenses\n' "$CNFS" ci one --json
  [ "$output" = '[{"gem":"one","status":"passed","specs":null,"lint":"no offenses"}]' ]
}

@test "ci takes gems from the matrix, and refuses one that is not in it" {
  ci_repo
  cd "$HOME/repo"
  PCM_ROWS='two\tpassed\t-\tno offenses\n' run "$CNFS" ci two
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "pcm run cnfs/ruby-ci -- ruby-ci two src=$HOME/repo tag=4.0.7" ]
  run "$CNFS" ci three
  [ "$status" -eq 64 ]
  [[ "$output" == *"three matches no gem in the CI matrix (one two)"* ]]
  # Patterns are globs over the matrix
  : > "$CALLS"
  PCM_ROWS='one\tpassed\t-\tno offenses\n' run "$CNFS" ci 'o*'
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "pcm run cnfs/ruby-ci -- ruby-ci one src=$HOME/repo tag=4.0.7" ]
}

@test "ci shows the rows and exits 1 when a gem failed; fails plainly when nothing ran" {
  ci_repo
  cd "$HOME/repo"
  PCM_ROWS='one\tfailed\t3 examples, 1 failure\tno offenses\n' PCM_RC=1 run --separate-stderr "$CNFS" ci one
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "one"$'\t'"failed"$'\t'"3 examples, 1 failure"$'\t'"no offenses" ]
  PCM_RC=126 run "$CNFS" ci one
  [ "$status" -eq 1 ]
  [[ "$output" == *"pcm run ruby-ci failed (exit 126) before testing anything"* ]]
}

@test "ci warns that uncommitted work is not tested; needs a repo with a workflow" {
  ci_repo
  touch "$HOME/repo/one/new.rb"
  cd "$HOME/repo"
  PCM_ROWS='one\tpassed\t-\t-\n' run "$CNFS" ci one
  [[ "$output" == *"uncommitted changes are not tested"* ]]
  rm "$HOME/repo/.github/workflows/ci.yml"
  run "$CNFS" ci
  [ "$status" -eq 1 ]
  [[ "$output" == *"no .github/workflows/ci.yml"* ]]
  cd "$HOME"
  run "$CNFS" ci
  [[ "$output" == *"not in a git repo"* ]]
}

# A repo with two engines: good meets every check; bad breaks several
check_repo() {
  local g
  mkdir -p "$HOME/eng/.github/workflows"
  printf 'jobs:\n  test:\n    strategy:\n      matrix:\n        gem: [ good ]\n' > "$HOME/eng/.github/workflows/ci.yml"
  # good: a test/dummy and a test_helper that keeps its schema; bad: a test/dummy and no test_helper
  mkdir -p "$HOME/eng/good/test/dummy/config" "$HOME/eng/bad/test/dummy/config"
  touch "$HOME/eng/good/test/dummy/config/database.yml" "$HOME/eng/bad/test/dummy/config/database.yml"
  for g in good bad; do
    mkdir -p "$HOME/eng/$g/lib/partitia/$g" "$HOME/eng/$g/app/views/things"
  done
  cat > "$HOME/eng/good/partitia-good.gemspec" <<'EOF'
  spec.name = "partitia-good"
  spec.required_ruby_version = ">= 3.2"
  spec.metadata["partitia.tenancy"] = "any"
  spec.metadata["partitia.requires"] = "partitia-support"
  spec.add_dependency "partitia-support"
  spec.add_dependency "rails"
EOF
  printf 'PLATFORMS\n  aarch64-linux-gnu\n  arm64-darwin\n  x86_64-linux-gnu\n\n' > "$HOME/eng/good/Gemfile.lock"
  printf 'require_relative "dummy/config/environment"\nrequire "rails/test_help"\n' > "$HOME/eng/good/test/test_helper.rb"
  printf 'module Partitia\n  module Good\n    class Engine < ::Rails::Engine\n      include Partitia::Support::Engine\n    end\n  end\nend\n' > "$HOME/eng/good/lib/partitia/good/engine.rb"
  mkdir -p "$HOME/eng/good/lib/generators/partitia/good/install"
  printf '%s\n' 'insert_into_file "f", "x", after: /y/, force: true' \
    'template "database.yml", "config/database.yml", force: true # §5: stock file only' \
    > "$HOME/eng/good/lib/generators/partitia/good/install/install_generator.rb"
  # Headless: a system page's template is the one views path a core gem may have
  rm -rf "$HOME/eng/good/app/views/things"
  mkdir -p "$HOME/eng/good/app/views/partitia/good/system" "$HOME/eng/good/app/controllers"
  touch "$HOME/eng/good/app/views/.keep" "$HOME/eng/good/app/views/partitia/good/system/gone.html"
  echo 'Partitia::Support::SystemPage.render(self, :gone)' > "$HOME/eng/good/app/controllers/gone_controller.rb"

  echo '  spec.name = "partitia-bad"' > "$HOME/eng/bad/partitia-bad.gemspec"
  printf 'PLATFORMS\n  arm64-darwin\n\n' > "$HOME/eng/bad/Gemfile.lock"
  printf 'class Engine < Rails::Engine\nend\n' > "$HOME/eng/bad/lib/partitia/bad/engine.rb"
  mkdir -p "$HOME/eng/bad/lib/generators/partitia/bad/views"
  echo 'template "x", "y", force: true' > "$HOME/eng/bad/lib/generators/partitia/bad/views/views_generator.rb"
  touch "$HOME/eng/bad/app/views/things/index.html.erb"
  git -C "$HOME/eng" init -q
}

@test "engine check passes a gem that meets the contract" {
  check_repo
  cd "$HOME/eng/good/lib"
  run "$CNFS" engine check good
  [ "$status" -eq 0 ]
  [[ "$output" == *"Every check passes (1 gems)"* ]]
  run "$CNFS" engine check good --all
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§3 registers"* ]]
}

@test "engine check lists what fails and warns, and exits 1" {
  check_repo
  cd "$HOME/eng"
  run "$CNFS" engine check bad
  [ "$status" -eq 1 ]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§10 required_ruby_version"* ]]
  [[ "$output" == *"§10 lockfile platform"$'\t'"x86_64-linux-gnu missing"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§10 CI matrix"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§10 test schema"* ]]
  [[ "$output" == *"§5 no overwrite"$'\t'"a generator overwrites with force: true: lib/generators/partitia/bad/views/views_generator.rb"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§1 namespace"$'\t'"lib/partitia/bad/engine.rb is not in module Partitia::Bad"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§3 registers"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§5 install generator"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§8 headless"$'\t'"views in a core gem (app/views/things/index.html.erb)"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§9 catalog"$'\t'"spec.metadata[\"partitia.tenancy\"] is missing"* ]]
  [[ "$output" != *"§8 views"* ]]
  [[ "$output" != *$'\t'"ok"$'\t'* ]]
  run "$CNFS" engine check
  [ "$status" -eq 1 ]
  [[ "$output" != *"good"* ]]
  run "$CNFS" engine check nope
  [ "$status" -eq 64 ]
  [[ "$output" == *"nope matches no gem dir (bad good)"* ]]
  # Patterns are globs; the list flags filter the rows
  run "$CNFS" engine check 'g*' --all --check='§3*'
  [ "$status" -eq 0 ]
  [ "$output" = "good"$'\t'"ok"$'\t'"§3 registers"$'\t'"-" ]
  run "$CNFS" engine check --status=warn
  [[ "$output" != *$'\t'"fail"$'\t'* ]]
}

@test "engine check takes the family's prefix from each gem's gemspec (appwork's, partitia's)" {
  check_repo
  local d="$HOME/eng/chat_room"
  printf 'jobs:\n  test:\n    strategy:\n      matrix:\n        gem: [ good, chat_room ]\n' > "$HOME/eng/.github/workflows/ci.yml"
  mkdir -p "$d/lib/appwork/chat_room" "$d/lib/generators/appwork/chat_room/install"
  printf '  spec.name = "appwork-chat_room"\n  spec.required_ruby_version = ">= 3.2"\n  spec.metadata["partitia.tenancy"] = "any"\n' > "$d/appwork-chat_room.gemspec"
  cp "$HOME/eng/good/Gemfile.lock" "$d/Gemfile.lock"
  printf 'module Appwork::ChatRoom\n  class Engine < ::Rails::Engine\n    include Partitia::Support::Engine\n  end\nend\n' > "$d/lib/appwork/chat_room/engine.rb"
  touch "$d/lib/generators/appwork/chat_room/install/install_generator.rb"
  cd "$HOME/eng"
  run "$CNFS" engine check good chat_room --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"chat_room"$'\t'"ok"$'\t'"§1 gem name"$'\t'"appwork-chat_room"* ]]
  [[ "$output" == *"chat_room"$'\t'"ok"$'\t'"§1 namespace"$'\t'"Appwork::ChatRoom"* ]]
  [[ "$output" == *"chat_room"$'\t'"ok"$'\t'"§5 install generator"$'\t'"appwork:chat_room:install"* ]]
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§1 namespace"$'\t'"Partitia::Good"* ]]
  # No <prefix>-<dir>.gemspec at all
  mv "$d/appwork-chat_room.gemspec" "$d/chat.gemspec"
  run "$CNFS" engine check chat_room
  [ "$status" -eq 1 ]
  [[ "$output" == *"chat_room"$'\t'"fail"$'\t'"§1 gem name"$'\t'"no single <prefix>-chat_room.gemspec"* ]]
}

@test "engine check: core gems are headless (ADR 0008); ui gems and appwork's ship screens, ERB warned" {
  check_repo
  cd "$HOME/eng"
  run "$CNFS" engine check good --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§8 headless"$'\t'"no views, layouts or front-end gems; system pages through Partitia::Support::SystemPage (1 file)"* ]]
  # A layout, and front-end gems
  mkdir -p good/app/views/layouts/partitia/good
  touch good/app/views/layouts/partitia/good/application.html.erb
  printf '  spec.add_dependency "turbo-rails"\n  spec.add_dependency("tailwindcss-rails", "~> 4")\n  spec.add_dependency "importmap-rails"\n' >> good/partitia-good.gemspec
  run "$CNFS" engine check good
  [ "$status" -eq 1 ]
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§8 headless"$'\t'"a layout in a core gem (app/views/layouts/partitia/good/application.html.erb)"* ]]
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§8 headless"$'\t'"front-end gem dependencies in a core gem: turbo-rails tailwindcss-rails importmap-rails"* ]]
  # A ui gem keeps its screens: ERB is a warning (screens are Phlex), front-end gems are fine
  mv good ui_kit
  mkdir -p ui_kit/app/views/things && touch ui_kit/app/views/things/index.html.erb
  mv ui_kit/partitia-good.gemspec ui_kit/partitia-ui_kit.gemspec
  sed -i.bak 's/partitia-good/partitia-ui_kit/' ui_kit/partitia-ui_kit.gemspec
  mv ui_kit/lib/partitia/good ui_kit/lib/partitia/ui_kit
  sed -i.bak 's/Good/UiKit/' ui_kit/lib/partitia/ui_kit/engine.rb
  printf 'jobs:\n  test:\n    strategy:\n      matrix:\n        gem: [ ui_kit ]\n' > .github/workflows/ci.yml
  run "$CNFS" engine check ui_kit
  [[ "$output" == *"ui_kit"$'\t'"warn"$'\t'"§8 views"$'\t'"ERB views ("*"screens are Phlex (ADR 0008"* ]]
  [[ "$output" != *"§8 headless"* ]]
  # appwork's engines ship screens by design (ADR 0008 §3)
  mv ui_kit/partitia-ui_kit.gemspec ui_kit/appwork-ui_kit.gemspec
  sed -i.bak 's/partitia-ui_kit/appwork-ui_kit/' ui_kit/appwork-ui_kit.gemspec
  mkdir -p ui_kit/lib/appwork && mv ui_kit/lib/partitia/ui_kit ui_kit/lib/appwork/ui_kit
  sed -i.bak 's/^module Partitia/module Appwork/' ui_kit/lib/appwork/ui_kit/engine.rb
  run "$CNFS" engine check ui_kit
  [[ "$output" == *"ui_kit"$'\t'"warn"$'\t'"§8 views"$'\t'"ERB views ("* ]]
  [[ "$output" != *"§8 headless"* ]]
}

@test "engine check: the catalog in the gemspec agrees with its dependencies and migrations (§9)" {
  check_repo
  cd "$HOME/eng"
  # A family dependency missing from partitia.requires
  echo '  spec.add_dependency "appwork-okf"' >> good/partitia-good.gemspec
  run "$CNFS" engine check good
  [ "$status" -eq 1 ]
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§9 catalog"$'\t'"partitia.requires lacks appwork-okf (gemspec dependencies)"* ]]
  sed -i.bak 's/"partitia.requires"] = "partitia-support"/"partitia.requires"] = "partitia-support appwork-okf"/' good/partitia-good.gemspec
  # Tables: db/migrate is the tenant plane
  mkdir -p good/db/migrate
  run "$CNFS" engine check good
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§9 catalog"$'\t'"partitia.tables is missing, and db/ has the tenant plane"* ]]
  echo '  spec.metadata["partitia.tables"] = "tenant"' >> good/partitia-good.gemspec
  run "$CNFS" engine check good --all
  [ "$status" -eq 0 ]
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§9 catalog"$'\t'"any-tenant, tables tenant"* ]]
  # A bad tenancy
  sed -i.bak 's/"partitia.tenancy"] = "any"/"partitia.tenancy"] = "both"/' good/partitia-good.gemspec
  run "$CNFS" engine check good
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§9 catalog"$'\t'"spec.metadata[\"partitia.tenancy\"] is both: single, multi or any"* ]]
}

# A gem-local home ($HOME/gems) of made-up engines, and the shipped catalog.rb beside the templates
catalog_home() {
  local name meta
  cp "$BATS_TEST_DIRNAME/../../rails/home/.config/rails/catalog.rb" "$TEMPLATES/catalog.rb"
  export RUBY_LOCAL_GEMS_HOME="$HOME/gems"
  for name in partitia-support partitia-tenanted appwork-okf appwork-odd; do
    mkdir -p "$HOME/src/$name"
    case "$name" in
      partitia-support) meta='s.metadata["partitia.tenancy"] = "any"; s.metadata["partitia.provides"] = "config logging"' ;;
      partitia-tenanted) meta='s.metadata["partitia.tenancy"] = "multi"; s.metadata["partitia.requires"] = "partitia-support"; s.metadata["partitia.tables"] = "global"' ;;
      appwork-okf) meta='s.metadata["partitia.tenancy"] = "any"; s.metadata["partitia.requires"] = "partitia-support appwork-gone"' ;;
      appwork-odd) meta='' ;;
    esac
    printf 'Gem::Specification.new do |s|\n  s.name = "%s"; s.version = "0.1"; s.summary = "x"; s.authors = ["x"]\n  %s\nend\n' "$name" "$meta" > "$HOME/src/$name/$name.gemspec"
    mkdir -p "$HOME/gems"
    ln -s "$HOME/src/$name" "$HOME/gems/$name"
  done
  mkdir -p "$HOME/src/partitia-tenanted/lib/generators/partitia/tenanted/install"
  touch "$HOME/src/partitia-tenanted/lib/generators/partitia/tenanted/install/install_generator.rb"
}

@test "engine list is the catalog of the linked engines: ENGINE STATUS first; --json gives lists" {
  command -v ruby >/dev/null || skip "no ruby"
  catalog_home
  run "$CNFS" engine list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  [[ "${lines[0]}" == "appwork-odd"$'\t'"uncatalogued"$'\t'* ]]
  [[ "${lines[1]}" == "appwork-okf"$'\t'"invalid"$'\t'"any"$'\t'*"requires appwork-gone, which is not linked"* ]]
  [ "${lines[3]}" = "partitia-tenanted"$'\t'"ok"$'\t'"multi"$'\t'"global"$'\t'"partitia-support"$'\t'"-"$'\t'"-" ]
  # install_after, installer and dir are --json's, and --columns'
  run "$CNFS" engine list partitia-tenanted --columns=engine,installer
  [ "$output" = "partitia-tenanted"$'\t'"partitia:tenanted:install" ]
  run env -u _ANFS_TABLE "$CNFS" engine ls --json
  [ "$status" -eq 0 ]
  ruby -rjson -e 'j = JSON.parse(ARGV[0]); s = j.find { |e| e["engine"] == "partitia-support" }
    exit 1 unless s["status"] == "ok" && s["provides"] == %w[config logging] && s["requires"] == [] && s["installer"].nil?' "$output"
  # Nothing linked
  RUBY_LOCAL_GEMS_HOME="$HOME/none" run "$CNFS" engine list
  [ "$status" -eq 0 ]
  [[ "$output" == *"no partitia or appwork engines linked"* ]]
}

@test "the catalog resolver's unit tests pass (catalog_test.rb)" {
  ruby -e 'require "minitest"' 2>/dev/null || skip "no ruby with minitest"
  run ruby "$BATS_TEST_DIRNAME/../../rails/tests/catalog_test.rb"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *" 0 failures, 0 errors"* ]]
}

@test "the partitia template's gem sources: its unit tests pass (gem_source_test.rb)" {
  ruby -e 'require "minitest"; require "thor"' 2>/dev/null || skip "no ruby with minitest and thor"
  run ruby "$BATS_TEST_DIRNAME/../../rails/tests/gem_source_test.rb"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *" 0 failures, 0 errors"* ]]
}

@test "what a recipe may say: its unit tests pass (recipe_test.rb)" {
  ruby -e 'require "minitest"; require "thor"; require "active_support"' 2>/dev/null || skip "no ruby with minitest, thor and activesupport"
  run ruby "$BATS_TEST_DIRNAME/../../rails/tests/recipe_test.rb"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *" 0 failures, 0 errors"* ]]
}

@test "new looks for recipes in CNFS_RECIPES_PATH first, then CNFS_APPS_HOME, then the shipped ones" {
  mkdir -p "$TEMPLATES/recipes" "$HOME/tb/recipes" "$HOME/more"
  echo shipped > "$TEMPLATES/recipes/single.yml"
  echo shipped > "$TEMPLATES/recipes/multi.yml"
  echo apps > "$HOME/apps/multi.yml"
  echo testbed > "$HOME/tb/recipes/single.yml"
  echo testbed > "$HOME/tb/recipes/sink.yml"
  echo more > "$HOME/more/sink.yml"
  export CNFS_APPS_HOME="$HOME/apps" CNFS_RECIPES_PATH="~/tb/recipes::$HOME/more"
  run "$CNFS" new single one
  [ "$status" -eq 0 ]
  grep -qx "rails new one (recipe $HOME/tb/recipes/single.yml)" "$CALLS"
  run "$CNFS" new sink two
  grep -qx "rails new two (recipe $HOME/tb/recipes/sink.yml)" "$CALLS"
  run "$CNFS" new multi three
  grep -qx "rails new three (recipe $HOME/apps/multi.yml)" "$CALLS"
  run "$CNFS" new nope four
  [ "$status" -eq 64 ]
  [[ "$output" == *"(there are: single sink multi)"* ]]
  # list shows the path's recipes not made yet; completion offers them
  run "$CNFS" list
  [[ "$output" == *"sink"$'\t'"not created"$'\t'"apps"$'\t'"~/tb/recipes/sink.yml"* ]]
  # Unset: as before
  unset CNFS_RECIPES_PATH
  run "$CNFS" new single five
  grep -qx "rails new five (recipe $TEMPLATES/recipes/single.yml)" "$CALLS"
}

@test "template apply runs app:template in the app with the template's path" {
  engine
  cd "$HOME/eng"
  run "$CNFS" template apply dev
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails app:template LOCATION=$XDG_CONFIG_HOME/rails/templates/dev.rb" ]
  : > "$CALLS"
  run "$CNFS" template apply main
  [ "$(cat "$CALLS")" = "rails app:template LOCATION=$XDG_CONFIG_HOME/rails/main.rb" ]
  run "$CNFS" template apply nope
  [ "$status" -eq 1 ]
}

# An app at $HOME/shop as cnfs services reads it, never booting it (bin/rails records a boot):
# $HOME/shop/cnfs/cnfs.yml lists $SERVICES (default authentik, telemetry, glitchtip), signin's
# development config says $ISSUER (default agreeing with pcm), the Gemfile has
# partitia-tenanted when $TENANTED is set, and partitia-support is a checkout ($HOME/gems/support,
# its dashboards'). A pcm that records how it was run and prints what the hooks print. The DSN's
# key is "sekrit": it must never be shown.
services_app() {
  local tgem="$HOME/gems/support"
  mkdir -p "$HOME/shop/config" "$HOME/shop/bin" "$HOME/shop/cnfs" "$tgem/dashboards"
  printf 'module Shop\n  class Application < Rails::Application\n  end\nend\n' > "$HOME/shop/config/application.rb"
  printf 'Rails.application.routes.draw do\n  mount Partitia::Signin::Engine => "/login-here"\nend\n' > "$HOME/shop/config/routes.rb"
  printf 'development:\n  issuer: %s\n  client_id: shop\ntest:\n  issuer: http://authentik.test/\n' \
    "${ISSUER:-http://localhost:9000/application/o/shop/}" > "$HOME/shop/config/partitia_signin.yml"
  printf 'source "https://rubygems.org"\ngem "partitia-support"\ngem "partitia-signin"\n%s' \
    "${TENANTED:+gem \"partitia-tenanted\"$'\n'}" > "$HOME/shop/Gemfile"
  printf 'PATH\n  remote: %s\n  specs:\n    partitia-support (0.1.0)\n\nGEM\n' "$tgem" > "$HOME/shop/Gemfile.lock"
  # A recipe's answers have symbols (install: :required)
  printf -- '---\ntemplates:\n  dev:\n    gems:\n      x:\n        install: :required\nservices: [%s]\n' \
    "${SERVICES-authentik, telemetry, glitchtip}" > "$HOME/shop/cnfs/cnfs.yml"
  printf '/log/*' > "$HOME/shop/.gitignore"
  cat > "$HOME/shop/bin/rails" <<'EOF'
#!/usr/bin/env bash
echo "bin/rails $*" >> "$CALLS"
EOF
  chmod +x "$HOME/shop/bin/rails"
  stub pcm <<'EOF'
echo "pcm $*" >> "$CALLS"
[[ " $* " == *" ${PCM_FAIL:-none} "* ]] && exit 1
case "$1 $2" in
  "bind authentik")
    host=localhost
    for a in "$@"; do [[ "$a" != host=* ]] || host="${a#host=}"; done
    printf 'ISSUER=http://%s:9000/application/o/shop/\nCLIENT_ID=shop\nCLIENT_TYPE=public\n' "$host" ;;
  "bind glitchtip") printf 'DSN=http://sekrit@localhost:8000/3\nINTERNAL_DSN=http://sekrit@glitchtip_web_1:8000/3\nORG=partitia\nPROJECT=shop\nURL=http://localhost:8000/partitia/issues?project=3\n' ;;
esac
exit 0
EOF
  # Dashboards come from partitia-support's checkout
  git -C "$tgem" init -q
  cd "$HOME/shop"
}

@test "services provisions each declared service through pcm, for the app" {
  services_app
  CNFS_PORT=4000 run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  # Read, not booted
  ! grep -q "^bin/rails" "$CALLS"
  grep -qx "pcm bind authentik --as cnfs/shop slug=shop redirect=http://localhost:4000/login-here/callback" "$CALLS"
  grep -qx "pcm bind glitchtip --as cnfs/shop org=partitia project=shop" "$CALLS"
  [ "${lines[0]}" = "authentik"$'\t'"provisioned"$'\t'"http://localhost:9000/application/o/shop/" ]
  [ "${lines[1]}" = "telemetry"$'\t'"provisioned"$'\t'"partitia-support's dashboards in Grafana (~/gems/support/dashboards)" ]
  [ "${lines[2]}" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in config/partitia_telemetry.local.yml" ]
  [ "${#lines[@]}" -eq 3 ]
  [[ "$output$stderr" != *sekrit* ]]
  run env -u _ANFS_TABLE "$CNFS" services --json
  [[ "$output" == '[{"service":"authentik","status":"provisioned",'* ]]
  [[ "$output" != *sekrit* ]]
}

@test "services also registers every tenant subdomain's callback, as a regex, when the app has tenanted" {
  SERVICES=authentik TENANTED=1 services_app
  CNFS_PORT=4000 run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  grep -qxF 'pcm bind authentik --as cnfs/shop slug=shop redirect=http://localhost:4000/login-here/callback redirect_regex=http://[a-z0-9-]+\.localhost:4000/login-here/callback' "$CALLS"
  CNFS_PORT=4000 run --separate-stderr "$CNFS" services --down
  grep -qxF 'pcm unbind authentik --as cnfs/shop slug=shop redirect=http://localhost:4000/login-here/callback redirect_regex=http://[a-z0-9-]+\.localhost:4000/login-here/callback' "$CALLS"
}

@test "services on CNFS_HOST: the callback and issuer on that host (an IP's sslip.io name), the issuer in the app's local yml" {
  services_app
  CNFS_HOST=172.31.16.185 CNFS_PORT=4000 run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  grep -qx "pcm bind authentik --as cnfs/shop slug=shop redirect=http://172-31-16-185.sslip.io:4000/login-here/callback host=172-31-16-185.sslip.io" "$CALLS"
  [ "${lines[0]}" = "authentik"$'\t'"provisioned"$'\t'"http://172-31-16-185.sslip.io:9000/application/o/shop/; issuer in config/partitia_signin.local.yml" ]
  run ruby -ryaml -e 'p YAML.load_file("config/partitia_signin.local.yml")'
  [ "$output" = '{"issuer" => "http://172-31-16-185.sslip.io:9000/application/o/shop/"}' ]
  [ "$(grep -cxF '/config/*.local.yml' .gitignore)" -eq 1 ]
  # Back on localhost the local issuer goes, and the app's own config is compared again
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "authentik"$'\t'"provisioned"$'\t'"http://localhost:9000/application/o/shop/; issuer removed from config/partitia_signin.local.yml" ]
  [ ! -e config/partitia_signin.local.yml ]
  grep -qx "pcm bind authentik --as cnfs/shop slug=shop redirect=http://localhost:3000/login-here/callback" "$CALLS"
  # --down takes it out too
  CNFS_HOST=172.31.16.185 run --separate-stderr "$CNFS" services
  printf 'client_id: shop\nissuer: x\n' > config/partitia_signin.local.yml
  CNFS_HOST=172.31.16.185 run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 0 ]
  grep -qx "pcm unbind authentik --as cnfs/shop slug=shop redirect=http://172-31-16-185.sslip.io:3000/login-here/callback host=172-31-16-185.sslip.io" "$CALLS"
  [ "${lines[0]}" = "authentik"$'\t'"deprovisioned"$'\t'"slug shop; issuer removed from config/partitia_signin.local.yml" ]
  run ruby -ryaml -e 'p YAML.load_file("config/partitia_signin.local.yml")'
  [ "$output" = '{"client_id" => "shop"}' ]
}

@test "services on an IP registers its tenants' callbacks on its sslip.io name; with CNFS_IP_DNS off none, and says so" {
  SERVICES=authentik TENANTED=1 services_app
  CNFS_HOST=172.31.16.185 run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  grep -qxF 'pcm bind authentik --as cnfs/shop slug=shop redirect=http://172-31-16-185.sslip.io:3000/login-here/callback redirect_regex=http://[a-z0-9-]+\.172-31-16-185\.sslip\.io:3000/login-here/callback host=172-31-16-185.sslip.io' "$CALLS"
  [[ "${lines[0]}" != *"no tenant callbacks"* ]]
  # Another wildcard DNS
  CNFS_HOST=10.0.0.7 CNFS_IP_DNS=nip.io run --separate-stderr "$CNFS" services
  grep -qxF 'pcm bind authentik --as cnfs/shop slug=shop redirect=http://10-0-0-7.nip.io:3000/login-here/callback redirect_regex=http://[a-z0-9-]+\.10-0-0-7\.nip\.io:3000/login-here/callback host=10-0-0-7.nip.io' "$CALLS"
  # off: the bare IP, no subdomains
  CNFS_HOST=172.31.16.185 CNFS_IP_DNS=off run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  grep -qx "pcm bind authentik --as cnfs/shop slug=shop redirect=http://172.31.16.185:3000/login-here/callback host=172.31.16.185" "$CALLS"
  [[ "${lines[0]}" == *"; no tenant callbacks: an IP has no subdomains (CNFS_IP_DNS is off)" ]]
}

@test "services puts the DSN in a gitignored local yml, merging, once" {
  services_app
  printf 'service_name: shop\n' > config/partitia_telemetry.local.yml
  run "$CNFS" services
  [ "$status" -eq 0 ]
  run ruby -ryaml -e 'p YAML.load_file("config/partitia_telemetry.local.yml")'
  [ "$output" = '{"service_name" => "shop", "error_dsn" => "http://sekrit@localhost:8000/3"}' ]
  [ "$(stat -c %a config/partitia_telemetry.local.yml 2>/dev/null || stat -f %Lp config/partitia_telemetry.local.yml)" = 600 ]
  [ "$(grep -cxF '/config/*.local.yml' .gitignore)" -eq 1 ]
  [ "$(head -n 1 .gitignore)" = "/log/*" ]
  run "$CNFS" services
  [ "$(grep -cxF '/config/*.local.yml' .gitignore)" -eq 1 ]
}

@test "services binds partitia-support's dashboards into telemetry, for every app the same, and writes no file of pcm's" {
  services_app
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  # Not as the app: two dependents with the same dashboards stop Grafana's provisioning
  grep -qx "pcm bind telemetry --as cnfs/partitia-support dashboards=$HOME/gems/support/dashboards" "$CALLS"
  grep -qx "pcm bind glitchtip --as cnfs/shop org=partitia project=shop" "$CALLS"
  [ ! -e "$XDG_CONFIG_HOME/anfs/tools/pcm" ]
  # Shared: an app's --down leaves them
  run "$CNFS" services --down
  ! grep -q 'unbind telemetry' "$CALLS"
  # A checkout without them, and none: said, and nothing made or bound
  rmdir "$HOME/gems/support/dashboards"
  : > "$CALLS"
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "telemetry"$'\t'"missing"$'\t'"no ~/gems/support/dashboards" ]
  [ ! -e "$HOME/gems/support/dashboards" ]
  rm "$HOME/shop/Gemfile.lock"
  RUBY_LOCAL_GEMS_HOME="$HOME/none" run --separate-stderr "$CNFS" services
  [[ "${lines[1]}" == "telemetry"$'\t'"missing"$'\t'"no checkout of partitia-support"* ]]
  ! grep -q 'bind telemetry' "$CALLS"
}

@test "services reports a signin config that disagrees with pcm, and exits 1" {
  SERVICES=authentik ISSUER=http://idp.example/ services_app
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 1 ]
  [ "$output" = "authentik"$'\t'"mismatch"$'\t'"development config: issuer http://idp.example/, pcm's http://localhost:9000/application/o/shop/" ]
}

@test "services: an unknown service is unsupported; no services, nothing to do" {
  SERVICES=mailpit services_app
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ "$output" = "mailpit"$'\t'"unsupported"$'\t'"~/shop/cnfs/cnfs.yml names it; cnfs services does not know it" ]
  ! grep -q '^pcm bind' "$CALLS"
  printf -- '---\nservices: []\n' > "$HOME/shop/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"No services: in ~/shop/cnfs/cnfs.yml"* ]]
  rm "$HOME/shop/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"shop has no cnfs/cnfs.yml"* ]]
  # A string will do; a yml beside the app is not read
  printf -- '---\nservices: mailpit\n' > "$HOME/shop.yml"
  printf -- '---\nservices: authentik\n' > "$HOME/shop/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [[ "$output" == "authentik"$'\t'"provisioned"* ]]
}

@test "services --down deprovisions with the same settings and stores nothing" {
  services_app
  run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 0 ]
  grep -qx "pcm unbind authentik --as cnfs/shop slug=shop redirect=http://localhost:3000/login-here/callback" "$CALLS"
  grep -qx "pcm unbind glitchtip --as cnfs/shop org=partitia project=shop" "$CALLS"
  [ "${lines[0]}" = "authentik"$'\t'"deprovisioned"$'\t'"slug shop" ]
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop" ]
  [ "${#lines[@]}" -eq 2 ]
  [ ! -e config/partitia_telemetry.local.yml ]
  PCM_FAIL=glitchtip run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "glitchtip"$'\t'"failed"$'\t'"pcm unbind glitchtip exited 1" ]
}

@test "services fails a row when pcm fails, and refuses an unknown secrets store" {
  services_app
  PCM_FAIL=authentik run --separate-stderr "$CNFS" services
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "authentik"$'\t'"failed"$'\t'"pcm bind authentik exited 1" ]
  [ "${lines[2]}" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in config/partitia_telemetry.local.yml" ]
  : > "$CALLS"
  CNFS_SECRETS_STORE=vault run "$CNFS" services
  [ "$status" -eq 1 ]
  [[ "$output" == *"CNFS_SECRETS_STORE is local or fnox, not 'vault'"* ]]
  [ ! -s "$CALLS" ]
}

@test "services with the fnox store pipes the DSN to fnox set in the app's fnox.toml" {
  services_app
  stub fnox <<'EOF'
echo "fnox $* in $PWD stdin=$(cat)" >> "$CALLS.fnox"
echo "fnox $*" >> "$CALLS"
EOF
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in PARTITIA_TELEMETRY_ERROR_DSN (fnox.toml)" ]
  grep -qx "fnox -c fnox.toml set PARTITIA_TELEMETRY_ERROR_DSN" "$CALLS"
  [ "$(cat "$CALLS.fnox")" = "fnox -c fnox.toml set PARTITIA_TELEMETRY_ERROR_DSN in $HOME/shop stdin=http://sekrit@localhost:8000/3" ]
  [ -f fnox.toml ]
  [ ! -e config/partitia_telemetry.local.yml ]
  [[ "$output$stderr" != *sekrit* ]]
  CNFS_SECRETS_STORE=fnox CNFS_FNOX_PROVIDER=op run "$CNFS" services
  grep -qx "fnox -c fnox.toml set -p op PARTITIA_TELEMETRY_ERROR_DSN" "$CALLS"
}

@test "services <app> is an app in CNFS_APPS_HOME" {
  services_app
  mkdir -p "$HOME/apps"
  mv "$HOME/shop" "$HOME/apps/shop"
  cd "$HOME"
  CNFS_APPS_HOME="$HOME/apps" run --separate-stderr "$CNFS" services shop
  [ "$status" -eq 0 ]
  [ -f "$HOME/apps/shop/config/partitia_telemetry.local.yml" ]
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" services nope
  [ "$status" -eq 1 ]
  run "$CNFS" services
  [[ "$output" == *"not in a Rails app or engine"* ]]
}

@test "server runs under fnox exec when the app has a fnox.toml" {
  mkdir -p "$HOME/app/config"
  touch "$HOME/app/config/application.rb" "$HOME/app/fnox.toml"
  stub fnox <<'EOF'
echo "fnox $*" >> "$CALLS"
EOF
  cd "$HOME/app"
  run "$CNFS" server 4126
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "fnox exec -- rails server -b 0.0.0.0 -p 4126" ]
}

@test "services --down takes the DSN out of the local store, and the file once it is empty" {
  services_app
  run "$CNFS" services
  [ -f config/partitia_telemetry.local.yml ]
  run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop; error_dsn removed from config/partitia_telemetry.local.yml" ]
  [ ! -e config/partitia_telemetry.local.yml ]
  printf 'service_name: shop\nerror_dsn: http://sekrit@localhost:8000/3\n' > config/partitia_telemetry.local.yml
  run --separate-stderr "$CNFS" services --down
  run ruby -ryaml -e 'p YAML.load_file("config/partitia_telemetry.local.yml")'
  [ "$output" = '{"service_name" => "shop"}' ]
  # Nothing there: nothing to say, and still deprovisioned
  run --separate-stderr "$CNFS" services --down
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop" ]
  [[ "$output$stderr" != *sekrit* ]]
}

@test "services --down with the fnox store runs fnox remove in the app's fnox.toml, only when it is there" {
  services_app
  stub fnox <<'EOF2'
echo "fnox $* in $PWD" >> "$CALLS"
EOF2
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 0 ]
  ! grep -q '^fnox' "$CALLS"
  printf '[secrets]\nPARTITIA_TELEMETRY_ERROR_DSN = { provider = "op", value = "x" }\n' > fnox.toml
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 0 ]
  grep -qx "fnox -c fnox.toml remove PARTITIA_TELEMETRY_ERROR_DSN in $HOME/shop" "$CALLS"
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop; error_dsn removed from PARTITIA_TELEMETRY_ERROR_DSN (fnox.toml)" ]
  stub fnox <<'EOF2'
exit 1
EOF2
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" services --down
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "glitchtip"$'\t'"failed"$'\t'"project partitia/shop gone; error_dsn not removed (fnox)" ]
}

# An app at $HOME/shop served at localhost:3000 (curl), with GlitchTip's and Grafana's APIs (curl
# too), and pcm's bind giving their read tokens. bin/rails answers the smoke probe with $PROBE and
# records the forced error; GlitchTip lists its event once it was reported. The IdP's redirect
# and the tokens carry "sekrit": it must never show.
smoke_app() {
  mkdir -p "$HOME/shop/config" "$HOME/shop/bin"
  touch "$HOME/shop/config/application.rb"
  printf 'Rails.application.routes.draw do\n  mount Partitia::Signin::Engine => "/login-here"\nend\n' > "$HOME/shop/config/routes.rb"
  : "${PROBE:=cnfs:slug\tshop\ncnfs:service\tshop\ncnfs:errors\ton\ncnfs:project\t3\ncnfs:signin\thttp://localhost:9000/application/o/shop/\n}"
  export PROBE REPORTED="$BATS_TEST_TMPDIR/reported"
  cat > "$HOME/shop/bin/rails" <<'EOF2'
#!/usr/bin/env bash
if [[ "$1" == partitia:iam:bootstrap ]]; then
  echo "bin/rails $* (RAILS_ENV=$RAILS_ENV)" >> "$CALLS"
  echo "boot noise"
  if [[ "${ROOT_STATE:-unclaimed}" == claimed ]]; then echo "ROOT=claimed"
  elif [[ "$ROOT_STATE" == broken ]]; then exit 1
  else printf 'ROOT=unclaimed\nLINK_TOKEN=tok3n-sekrit\n'; fi
elif [[ "$3 $4" == *Rails.error.report* ]]; then
  echo "bin/rails $1 $2 $3 error $5" >> "$CALLS"
  echo "$5" > "$REPORTED"
else
  echo "bin/rails $1 $2 $3 probe" >> "$CALLS"
  echo "boot noise"
  printf '%b' "$PROBE"
fi
EOF2
  chmod +x "$HOME/shop/bin/rails"
  export SMOKE_APIS="$BATS_TEST_TMPDIR/smoke-apis"
  cat > "$SMOKE_APIS" <<'EOF2'
case "$url" in
  http://localhost:8000/api/0/projects/partitia/shop/events/)
    [[ "$(cat)" == "Authorization: Bearer gt-sekrit" ]] || exit 22
    [[ -f "$REPORTED" && -z "${GT_EMPTY:-}" ]] || { echo '[]'; exit; }
    printf '[{"eventID":"new","contexts":{}},{"eventID":"e1","contexts":{"rails.error":{"cnfs_smoke":"%s"}},"context":null}]\n' "$(cat "$REPORTED")"
    exit ;;
  http://localhost:8080/grafana/api/datasources/proxy/uid/tempo/api/search\?*)
    [[ "$(cat)" == "Authorization: Bearer gf-sekrit" ]] || exit 22
    if [[ -n "${TEMPO_EMPTY:-}" ]]; then echo '{"traces":[]}'
    else
      printf '{"traces":[{"traceID":"old","rootTraceName":"x","startTimeUnixNano":"1000"},{"traceID":"abc123","rootTraceName":"partitia_signin.sessions_controller.login_start","startTimeUnixNano":"%s000000000"}]}\n' "$(( $(date +%s) + 5 ))"
    fi
    exit ;;
esac
EOF2
  stub curl <<'EOF2'
url="${*: -1}"
echo "curl $url" >> "$CALLS"
[[ "$*" != *sekrit* ]] || echo "a secret in curl's arguments" >> "$CALLS"
source "$SMOKE_APIS"
case "$url" in
  */up) printf '%s' "${UP_CODE:-200}" ;;
  */login) printf '%s\n' "${LOGIN:-302 http://localhost:9000/application/o/authorize/?client_id=shop&state=sekrit}" ;;
esac
EOF2
  stub pcm <<'EOF2'
case "$*" in
  "ls --json") printf '[{"container":"glitchtip","status":"%s"},{"container":"telemetry","status":"running"}]\n' "${GT_STATUS:-running}" ;;
  "bind glitchtip --as cnfs/shop token=read org=partitia project=shop")
    echo "pcm bind glitchtip" >> "$CALLS"
    [[ -z "${GT_FAIL:-}" ]] || { printf 'podman says\nbind: no web container\nnext: pcm up glitchtip\n' >&2; exit 1; }
    printf 'DSN=http://sekrit@localhost:8000/3\nURL=http://localhost:8000/partitia/issues?project=3\nAPI_TOKEN=gt-sekrit\n' ;;
  "bind telemetry --as cnfs/smoke token=read")
    echo "pcm bind telemetry" >> "$CALLS"
    printf 'GRAFANA_URL=http://localhost:8080/grafana\nGRAFANA_TOKEN=gf-sekrit\nOTLP_HTTP=http://x:4318\n' ;;
  "exec -s server authentik -- printenv AUTHENTIK_BOOTSTRAP_PASSWORD")
    echo "pcm exec authentik printenv" >> "$CALLS"
    echo "pw-sekrit" ;;
  *) echo "pcm $*" >> "$CALLS"; exit 2 ;;
esac
EOF2
  cd "$HOME/shop"
}

# curl for smoke --login: the app at $BASE (default http://localhost:3000) and authentik's
# authorize endpoint and flow executor, which accept akadmin with password pw-sekrit (sent on
# stdin). The state, code and link token carry "sekrit": none of it may show.
login_curl() {
  export AK_SIGNED_IN="$BATS_TEST_TMPDIR/ak-signed-in"
  stub curl <<'EOF2'
url="${*: -1}" out="" data="" base="${BASE:-http://localhost:3000}"
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do [[ "${args[$i]}" == -o ]] && out="${args[$((i + 1))]}"; done
[[ " $* " != *" --data-binary @- "* ]] || data="$(cat)"
echo "curl $url" >> "$CALLS"
source "$SMOKE_APIS"
[[ -z "$data" ]] || echo "$data" >> "$CALLS.stdin"
case "$url" in
  */up) printf '200' ;;
  */login-here/login | */login-here/login\?link_token=*)
    printf '302 http://localhost:9000/application/o/authorize/?client_id=shop&state=sekrit\n' ;;
  http://localhost:9000/application/o/authorize/*)
    if [[ -f "$AK_SIGNED_IN" ]]; then printf '302 %s/login-here/callback?code=sekrit&state=sekrit\n' "$base"
    else printf '302 http://localhost:9000/if/flow/default-authentication-flow/?next=%%2Fapplication%%2Fo%%2Fauthorize%%2F%%3Fstate%%3Dsekrit\n'; fi ;;
  http://localhost:9000/api/v3/flows/executor/default-authentication-flow/\?query=*)
    case "$data" in
      "") echo '{"component":"ak-stage-identification"}' ;;
      *ak-stage-identification*akadmin*) echo '{"component":"ak-stage-password"}' ;;
      *ak-stage-identification*) echo '{"component":"ak-stage-identification","response_errors":{"uid_field":["no"]}}' ;;
      *'"password":"pw-sekrit"'*) touch "$AK_SIGNED_IN"; echo '{"component":"xak-flow-redirect","to":"/application/o/authorize/?state=sekrit"}' ;;
      *) echo '{"component":"ak-stage-password","response_errors":{"password":["wrong"]}}' ;;
    esac ;;
  */login-here/callback*) printf '302 %s\n' "${CALLBACK_TO:-$base/me}" ;;
  */me)
    # /me as Phlex renders it (partitia-ui's shell): one line, attributes after the id
    if [[ -n "${ME_ALERT:-}" ]]; then printf '<main class="m"><div role="alert" class="a"><div class="d"><p id="alert">%s</p></div></div><div class="c"><h3>Not signed in</h3></div></main>\n' "$ME_ALERT" > "$out"
    else printf '<dl class="g"><dt class="t">Principal</dt><dd id="principal" class="v">urn:partitia:iam::abc:user/1 (root)</dd><dt class="t">Database</dt><dd id="database" class="v">storage/development.sqlite3</dd></dl>\n' > "$out"; fi
    printf '200' ;;
  *) printf '000' ;;
esac
EOF2
}

@test "smoke checks /up, the login redirect, an error in GlitchTip and a trace in Tempo" {
  smoke_app
  run --separate-stderr "$CNFS" smoke
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "/up"$'\t'"ok"$'\t'"200 from http://localhost:3000" ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"ok"$'\t'"302 to http://localhost:9000 (the issuer's host)" ]
  [ "${lines[2]}" = "error"$'\t'"ok"$'\t'"event e1 in GlitchTip partitia/shop" ]
  [ "${lines[3]}" = "trace"$'\t'"ok"$'\t'"abc123 (partitia_signin.sessions_controller.login_start) for service.name shop" ]
  [ "${#lines[@]}" -eq 4 ]
  [[ "$output$stderr" != *sekrit* ]]
  grep -qx "bin/rails runner -e development probe" "$CALLS"
  grep -q "^bin/rails runner -e development error [0-9]*-[0-9]*$" "$CALLS"
  grep -qx "curl http://localhost:3000/login-here/login" "$CALLS"
  # Tempo is asked for the service, through Grafana's data source; no token in an argument
  grep -q '^curl http://localhost:8080/grafana/api/datasources/proxy/uid/tempo/api/search?q=%7Bresource.service.name%3D%22shop%22%7D&' "$CALLS"
  ! grep -q 'a secret in\|pcm exec' "$CALLS"
  # The binds ask for their time and do not stream
  [ "$(grep -c '"method":"pcm.container.bind".*"rpc_timeout":300}}$' "$CALLS.rpc")" -eq 2 ]
  run env -u _ANFS_TABLE "$CNFS" smoke --url http://127.0.0.1:4100/ --json
  [[ "$output" == '[{"check":"/up","status":"ok","detail":"200 from http://127.0.0.1:4100"},'* ]]
  CNFS_HOST=172.31.16.185 run --separate-stderr "$CNFS" smoke --timeout 0
  [ "${lines[0]}" = "/up"$'\t'"ok"$'\t'"200 from http://172-31-16-185.sslip.io:3000" ]
}

@test "smoke fails each check that does not hold, with what to do, and exits 1" {
  smoke_app
  UP_CODE=000 LOGIN="302 http://evil.example/authorize?state=sekrit" TEMPO_EMPTY=1 \
    PROBE="${PROBE/project\\t3/project\\t9}" run --separate-stderr "$CNFS" smoke --timeout 0
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "/up"$'\t'"fail"$'\t'"nothing at http://localhost:3000 (cnfs up; --url)" ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"fail"$'\t'"302 to http://evil.example, not the issuer's host http://localhost:9000" ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"the app's error_dsn is project 9, not GlitchTip partitia/shop's 3 (cnfs services)" ]
  [ "${lines[3]}" = "trace"$'\t'"fail"$'\t'"no trace for service.name shop in Tempo after 0s" ]
  [[ "$output$stderr" != *sekrit* ]]
  ! grep -q ' error ' "$CALLS"
  UP_CODE=503 LOGIN="200 " GT_FAIL=1 run --separate-stderr "$CNFS" smoke --timeout 0
  [ "${lines[0]}" = "/up"$'\t'"fail"$'\t'"503 from http://localhost:3000/up, not 200" ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"fail"$'\t'"200, not a 302 to the IdP" ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"pcm bind glitchtip gave no read token" ]
  # A check starts nothing: a service that is not up is said
  : > "$CALLS"
  GT_STATUS=stopped run --separate-stderr "$CNFS" smoke --timeout 0
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"glitchtip is stopped (pcm up glitchtip)" ]
  ! grep -q 'bind glitchtip\| error ' "$CALLS"
}

@test "smoke waits for GlitchTip up to the timeout; error reporting off and no signin are said" {
  smoke_app
  GT_EMPTY=1 run --separate-stderr "$CNFS" smoke --timeout 1
  [ "$status" -eq 1 ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"the error is not in GlitchTip partitia/shop after 1s" ]
  [ "${lines[3]}" = "trace"$'\t'"ok"$'\t'"abc123 (partitia_signin.sessions_controller.login_start) for service.name shop" ]
  : > "$CALLS"
  PROBE='cnfs:slug\tshop\ncnfs:service\tshop\ncnfs:errors\toff\n' run --separate-stderr "$CNFS" smoke
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "/auth/login"$'\t'"skip"$'\t'"no partitia-signin in the app" ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"error reporting is off in the app: no error_dsn (cnfs services)" ]
  ! grep -q 'glitchtip\| error ' "$CALLS"
}

@test "smoke refuses a URL that is not a base URL and a timeout that is not seconds" {
  smoke_app
  run "$CNFS" smoke --url http://localhost:3000/up
  [ "$status" -eq 64 ]
  [[ "$output" == *"not a base URL"* ]]
  run "$CNFS" smoke --timeout soon
  [ "$status" -eq 64 ]
  [ ! -s "$CALLS" ]
}

@test "smoke --login signs in through authentik's flow executor, claiming root, and shows no secret" {
  smoke_app
  login_curl
  run --separate-stderr "$CNFS" smoke --login
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "login"$'\t'"ok"$'\t'"akadmin signed in on http://localhost:3000: /me urn:partitia:iam::abc:user/1 (root) in storage/development.sqlite3; claimed root with its bootstrap link token" ]
  [ "${#lines[@]}" -eq 5 ]
  grep -qx "bin/rails partitia:iam:bootstrap (RAILS_ENV=development)" "$CALLS"
  # The link token goes to the app's login; the password only on curl's stdin, never an argument
  grep -qx "curl http://localhost:3000/login-here/login?link_token=tok3n-sekrit" "$CALLS"
  grep -q '"password":"pw-sekrit"' "$CALLS.stdin"
  ! grep -q pw-sekrit "$CALLS"
  grep -qx "curl http://localhost:3000/me" "$CALLS"
  [[ "$output$stderr" != *sekrit* ]]
}

@test "smoke --login on a claimed root signs in with no token; --host signs in on a tenant" {
  PROBE='cnfs:slug\tshop\ncnfs:service\tshop\ncnfs:errors\ton\ncnfs:signin\thttp://localhost:9000/application/o/shop/\ncnfs:tenanted\n'
  smoke_app
  login_curl
  run --separate-stderr "$CNFS" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"a multi-tenant app signs in on a tenant: --host <subdomain>.localhost" ]
  ! grep -q bootstrap "$CALLS"
  : > "$CALLS"
  ROOT_STATE=claimed BASE=http://acme.localhost:3000 run --separate-stderr "$CNFS" smoke --login --host acme.localhost --timeout 0
  [ "${lines[2]}" = "login"$'\t'"ok"$'\t'"akadmin signed in on http://acme.localhost:3000: /me urn:partitia:iam::abc:user/1 (root) in storage/development.sqlite3" ]
  grep -qx "bin/rails partitia:iam:bootstrap TENANT=acme (RAILS_ENV=development)" "$CALLS"
  grep -qx "curl http://acme.localhost:3000/login-here/login" "$CALLS"
  run "$CNFS" smoke --login --host 'acme.localhost/x'
  [ "$status" -eq 64 ]
}

@test "smoke in a multi-tenant app: the apex login is a 404; --host checks a tenant's redirect" {
  PROBE='cnfs:slug\tshop\ncnfs:service\tshop\ncnfs:errors\ton\ncnfs:signin\thttp://localhost:9000/application/o/shop/\ncnfs:tenanted\n'
  smoke_app
  LOGIN="404 " run --separate-stderr "$CNFS" smoke --timeout 0
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"ok"$'\t'"404 on the apex: no sign-in there (--host <subdomain>.localhost checks a tenant's)" ]
  grep -qx "curl http://localhost:3000/login-here/login" "$CALLS"
  run --separate-stderr "$CNFS" smoke --timeout 0
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"fail"$'\t'"302 on the apex, not a 404: a multi-tenant app's apex is no sign-in (partitia-tenanted)" ]
  : > "$CALLS"; rm -f "$REPORTED"
  run --separate-stderr "$CNFS" smoke --host acme.localhost --timeout 0
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"ok"$'\t'"302 to http://localhost:9000 (the issuer's host)" ]
  grep -qx "curl http://acme.localhost:3000/login-here/login" "$CALLS"
  [[ "$output$stderr" != *sekrit* ]]
}

@test "smoke --login fails on a wrong password, a refused sign-in or no bootstrap task" {
  smoke_app
  login_curl
  CNFS_LOGIN_PASSWORD=nope run --separate-stderr "$CNFS" smoke --login --timeout 0
  [ "$status" -eq 1 ]
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"authentik refused akadmin's password (password)" ]
  ! grep -q "printenv" "$CALLS"
  CALLBACK_TO=http://localhost:3000/ run --separate-stderr "$CNFS" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"/login-here/callback sent us to http://localhost:3000/, not /me: the sign-in was refused (log/development.log)" ]
  # A refused sign-in lands on /me with its reason (signin's after_failure_path)
  rm -f "$AK_SIGNED_IN"
  ME_ALERT="You are not invited" run --separate-stderr "$CNFS" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"the sign-in was refused: You are not invited (log/development.log)" ]
  ROOT_STATE=broken run --separate-stderr "$CNFS" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"bin/rails partitia:iam:bootstrap failed (partitia-iam with the task?)" ]
  [[ "$output$stderr" != *sekrit* ]]
}

@test "smoke without --login signs in nowhere" {
  smoke_app
  run --separate-stderr "$CNFS" smoke
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  ! grep -q 'bootstrap\|printenv' "$CALLS"
}

@test "bootstrap runs the task with the app's URL on CNFS_HOST, a tenant's subdomain on it" {
  smoke_app
  run --separate-stderr "$CNFS" bootstrap
  [ "$status" -eq 0 ]
  grep -qx "bin/rails partitia:iam:bootstrap URL=http://localhost:3000 (RAILS_ENV=development)" "$CALLS"
  [[ "$output" == *"LINK_TOKEN=tok3n-sekrit"* ]]
  CNFS_HOST=172.31.16.185 CNFS_PORT=3601 run --separate-stderr "$CNFS" bootstrap
  grep -qx "bin/rails partitia:iam:bootstrap URL=http://172-31-16-185.sslip.io:3601 (RAILS_ENV=development)" "$CALLS"
  # A tenant on an IP: its subdomain of the sslip.io name, and smoke next on it
  CNFS_HOST=172.31.16.185 CNFS_PORT=3601 run --separate-stderr "$CNFS" bootstrap --tenant acme
  grep -qx "bin/rails partitia:iam:bootstrap TENANT=acme URL=http://acme.172-31-16-185.sslip.io:3601 (RAILS_ENV=development)" "$CALLS"
  [[ "$stderr" == *"cnfs smoke --host acme.172-31-16-185.sslip.io"* ]]
  CNFS_HOST=172.31.16.185 CNFS_IP_DNS=off CNFS_PORT=3601 run --separate-stderr "$CNFS" bootstrap
  grep -qx "bin/rails partitia:iam:bootstrap URL=http://172.31.16.185:3601 (RAILS_ENV=development)" "$CALLS"
  run --separate-stderr "$CNFS" bootstrap --tenant acme
  grep -qx "bin/rails partitia:iam:bootstrap TENANT=acme URL=http://acme.localhost:3000 (RAILS_ENV=development)" "$CALLS"
  # The platform has no address of its own: no URL unless given
  run --separate-stderr "$CNFS" bootstrap --tenant platform
  grep -qx "bin/rails partitia:iam:bootstrap TENANT=platform (RAILS_ENV=development)" "$CALLS"
  run --separate-stderr "$CNFS" bootstrap --tenant acme --url http://acme.example.test:3000/
  grep -qx "bin/rails partitia:iam:bootstrap TENANT=acme URL=http://acme.example.test:3000 (RAILS_ENV=development)" "$CALLS"
}

@test "bootstrap refuses a tenant on a bare IP (CNFS_IP_DNS off), a bad subdomain and a bad URL" {
  smoke_app
  CNFS_HOST=172.31.16.185 CNFS_IP_DNS=off run "$CNFS" bootstrap --tenant acme
  [ "$status" -eq 64 ]
  [[ "$output" == *"is an IP with CNFS_IP_DNS off"* ]]
  run "$CNFS" bootstrap --tenant 'Acme!'
  [ "$status" -eq 64 ]
  run "$CNFS" bootstrap --url http://localhost:3000/x
  [ "$status" -eq 64 ]
  ! grep -q bootstrap "$CALLS"
}

@test "next: hints after new, services, server (an app with partitia-iam) and bootstrap; -q none" {
  export CNFS_APPS_HOME="$HOME/apps"
  run "$CNFS" new demo
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "next: cnfs up -d demo" ]
  run "$CNFS" new demo2 -q
  [[ "$output" != *"next:"* ]]
  unset CNFS_APPS_HOME

  # services: on stderr, stdout stays the table; none after --down or a failure
  services_app
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [[ "$output" != *"next:"* ]]
  [[ "$stderr" == *"next: cnfs up -d"* ]]
  run --separate-stderr "$CNFS" services --down
  [[ "$stderr" != *"next:"* ]]
  PCM_FAIL=glitchtip run --separate-stderr "$CNFS" services
  [ "$status" -eq 1 ]
  [[ "$stderr" != *"next:"* ]]

  # server: bootstrap, on the port it serves, only with partitia-iam
  mkdir -p "$HOME/app/config"
  touch "$HOME/app/config/application.rb"
  cd "$HOME/app"
  run "$CNFS" server 4125
  [[ "$output" != *"next:"* ]]
  echo "    partitia-iam (0.1.0)" > Gemfile.lock
  CNFS_PORT=4125 run "$CNFS" server 4125
  [ "${lines[-1]}" = "next: cnfs bootstrap" ]
  # bootstrap finds the port up took: no --url
  run "$CNFS" server 4126
  [ "${lines[-1]}" = "next: cnfs bootstrap" ]

  # bootstrap: smoke, on stderr (stdout is ROOT=, LINK_TOKEN=, LOGIN_URL=)
  smoke_app
  cd "$HOME/shop"
  run --separate-stderr "$CNFS" bootstrap
  [ "$status" -eq 0 ]
  [[ "$output" == *"LINK_TOKEN="* && "$output" != *"next:"* ]]
  [[ "$stderr" == *"next: cnfs smoke"* ]]
  run --separate-stderr "$CNFS" bootstrap --tenant acme
  [[ "$stderr" == *"next: cnfs smoke --host acme.localhost"* ]]
}

# A repo of gems one and two (with tests), a CI workflow naming them, and a bundle and mise that
# record how they were run: bundle prints Minitest's or RuboCop's summary, failing for $FAIL_GEM
gems_repo() {
  ci_repo
  local g
  for g in one two; do
    mkdir -p "$HOME/repo/$g/test" "$HOME/repo/$g/lib/$g"
    touch "$HOME/repo/$g/x-$g.gemspec"
  done
  stub mise <<'EOF'
echo "mise $1 $2 $3" >> "$CALLS"
shift 3
exec "$@"
EOF
  stub bundle <<'EOF'
g="${PWD##*/}"
echo "bundle $* in $g RUBYLIB=${RUBYLIB-unset}" >> "$CALLS"
rc=0; [[ "$g" != "${FAIL_GEM:-}" ]] || rc=1
case "$2" in
  rake)
    if [[ $rc -eq 0 ]]; then echo "3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"
    else printf 'rails test test/models/x_test.rb:12\n3 runs, 6 assertions, 1 failures, 0 errors, 0 skips\n'; fi ;;
  rubocop)
    if [[ $rc -eq 0 ]]; then echo "9 files inspected, no offenses detected"
    else echo "9 files inspected, 2 offenses detected"; fi ;;
esac
exit $rc
EOF
  export RUBYLIB=/person/checkouts
}

# gems_repo's gems as audit sees them: one an engine (test/dummy, a brakeman.ignore, a lockfile),
# two neither app nor lockfile; brakeman and bundle-audit stubs that record how they ran and
# write their JSON reports (FINDINGS=1: a warning in one, and an advisory listed per platform)
audit_repo() {
  gems_repo
  mkdir -p "$HOME/repo/one/test/dummy/config" "$HOME/repo/one/config"
  touch "$HOME/repo/one/test/dummy/config/application.rb" "$HOME/repo/one/config/brakeman.ignore" "$HOME/repo/one/Gemfile.lock"
  stub brakeman <<'EOF2'
[[ "$1" != --version ]] || { echo "brakeman 8.1.1"; exit 0; }
echo "brakeman $* RUBYLIB=${RUBYLIB-unset} BUNDLE_GEMFILE=${BUNDLE_GEMFILE-unset}" >> "$CALLS"
o=""; while [[ $# -gt 0 ]]; do [[ "$1" != -o ]] || o="$2"; shift; done
if [[ -n "${FINDINGS:-}" ]]; then
  w='[{"warning_type":"Redirect","confidence":"Weak","file":"../../app/controllers/x_controller.rb","line":5,"message":"Possible unprotected redirect"}]'
else w='[]'; fi
printf '{"warnings":%s,"ignored_warnings":[{}],"errors":[]}' "$w" > "$o"
EOF2
  stub bundle-audit <<'EOF2'
echo "bundle-audit $* in ${PWD##*/}" >> "$CALLS"
[[ "$1" == check ]] || exit "${UPDATE_RC:-0}"
o=""; while [[ $# -gt 0 ]]; do [[ "$1" != -o ]] || o="$2"; shift; done
if [[ -n "${FINDINGS:-}" ]]; then
  a='{"type":"unpatched_gem","gem":{"name":"rack","version":"3.2.6"},"advisory":{"id":"CVE-2026-1","cve":"2026-1","criticality":"high","title":"Rack is slow"}}'
  printf '{"results":[%s,%s]}' "$a" "$a" > "$o"; exit 1
fi
printf '{"results":[]}' > "$o"
EOF2
  cd "$HOME/repo"
}

@test "audit: brakeman through the engine's dummy with the engine added, bundler-audit in its dir; rows and totals" {
  audit_repo
  run --separate-stderr "$CNFS" audit
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "one"$'\t'"passed"$'\t'"0 warnings, 1 ignored"$'\t'"0 advisories"$'\t'[0-9]*.[0-9]s ]]
  [[ "${lines[1]}" == "two"$'\t'"passed"$'\t'"no app or dummy"$'\t'"no Gemfile.lock"$'\t'[0-9]*.[0-9]s ]]
  [[ "$stderr" == *"Total: 2 gems, 0 warnings (1 ignored), 0 advisories, in "* ]]
  # The ignore file and an absolute engine path (a relative one is the dummy's), outside any bundle
  grep -qxF "brakeman -q --no-pager --no-exit-on-warn --no-exit-on-error -f json -o $XDG_STATE_HOME/anfs/tools/cnfs/audit/one.brakeman.json -i $HOME/repo/one/config/brakeman.ignore --add-engines-path $HOME/repo/one $HOME/repo/one/test/dummy RUBYLIB=unset BUNDLE_GEMFILE=unset" "$CALLS"
  grep -qxF "bundle-audit update --quiet in repo" "$CALLS"
  grep -qxF "bundle-audit check --no-update -F json -o $XDG_STATE_HOME/anfs/tools/cnfs/audit/one.bundler-audit.json in one" "$CALLS"
  [ "$(grep -c '^brakeman' "$CALLS")" -eq 1 ]
  # --offline: no update; a failed update is a warning, not a stop
  : > "$CALLS"
  run --separate-stderr "$CNFS" audit one --offline
  ! grep -q update "$CALLS"
  UPDATE_RC=1 run --separate-stderr "$CNFS" audit one
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"advisory database was not updated"* ]]
}

@test "audit: a finding fails the gem, is listed on stderr (an advisory once), exit 1; --summary and --json" {
  audit_repo
  FINDINGS=1 run --separate-stderr "$CNFS" audit one
  [ "$status" -eq 1 ]
  [[ "$output" == "one"$'\t'"failed"$'\t'"1 warning, 1 ignored"$'\t'"1 advisory"$'\t'* ]]
  [[ "$stderr" == *"one: Redirect (Weak) ../../app/controllers/x_controller.rb:5 Possible unprotected redirect"* ]]
  [[ "$stderr" == *"one: rack 3.2.6 CVE-2026-1 (high) Rack is slow"* ]]
  [ "$(grep -c 'Rack is slow' <<< "$stderr")" -eq 1 ]
  [[ "$stderr" == *"Total: 1 gem, 1 warning (1 ignored), 1 advisory; 1 failed, in "* ]]
  FINDINGS=1 run --separate-stderr "$CNFS" audit --summary
  [ "$status" -eq 1 ]
  [[ "$output" == "Total: 2 gems, 1 warning (1 ignored), 1 advisory; 1 failed, in "* ]]
  FINDINGS=1 _ANFS_TABLE= run --separate-stderr "$CNFS" audit --summary --json
  [[ "$output" =~ ^\{\"gems\":2,\"failed\":1,\"warnings\":1,\"ignored\":1,\"advisories\":1,\"seconds\":[0-9]+\.[0-9]\}$ ]]
  _ANFS_TABLE= run --separate-stderr "$CNFS" audit --json
  [[ "$output" == '[{"gem":"one","status":"passed","warnings":"0 warnings, 1 ignored","cves":"0 advisories","time":"'* ]]
}

@test "audit: a tool that fails is an error row; a missing tool or a bad CNFS_RELEASE_AUDIT stops it" {
  audit_repo
  stub brakeman <<'EOF2'
[[ "$1" != --version ]] || exit 0
echo "parse explosion" >&2; exit 3
EOF2
  run --separate-stderr "$CNFS" audit one --offline
  [ "$status" -eq 1 ]
  [[ "$output" == "one"$'\t'"error"$'\t'"brakeman failed"$'\t'"0 advisories"$'\t'* ]]
  [[ "$stderr" == *"one: brakeman exited 3 (~/.local/state/anfs/tools/cnfs/audit/one.brakeman.log)"* ]]
  CNFS_RELEASE_AUDIT=sometimes run --separate-stderr "$CNFS" audit one
  [ "$status" -eq 64 ]
  [[ "$stderr" == *"CNFS_RELEASE_AUDIT is off, warn or block, not 'sometimes'"* ]]
  rm "$BATS_TEST_TMPDIR/bin/brakeman"
  PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" run --separate-stderr "$CNFS" audit one
  [ "$status" -eq 69 ]
  [[ "$stderr" == *"brakeman is not installed"* ]]
}

@test "test runs Minitest in the gem you are in, under the CI Ruby, without gem-local's RUBYLIB" {
  gems_repo
  cd "$HOME/repo/one/lib"
  run --separate-stderr "$CNFS" test
  [ "$status" -eq 0 ]
  [[ "$output" == "one"$'\t'"passed"$'\t'"3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"$'\t'"-"$'\t'[0-9]*.[0-9]s ]]
  [ "$(cat "$CALLS")" = "mise exec ruby@4.0.7 --"$'\n'"bundle exec rake test in one RUBYLIB=unset" ]
  [[ "$stderr" == *"Ruby 4.0.7: one"* ]]
  [ -f "$XDG_STATE_HOME/anfs/tools/cnfs/test/one.test.log" ]
  # In the repo, outside a gem: all of the matrix; --rubocop runs RuboCop too
  cd "$HOME/repo"
  : > "$CALLS"
  run --separate-stderr "$CNFS" test --rubocop
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "one"$'\t'"passed"$'\t'"3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"$'\t'"no offenses"$'\t'[0-9]*.[0-9]s ]]
  [[ "${lines[1]}" == "two"$'\t'"passed"$'\t'"3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"$'\t'"no offenses"$'\t'[0-9]*.[0-9]s ]]
  grep -qx "bundle exec rubocop in two RUBYLIB=unset" "$CALLS"
  # CNFS_RUBY wins over the workflow's
  : > "$CALLS"
  CNFS_RUBY=4.0.6 run --separate-stderr "$CNFS" test two
  grep -qx "mise exec ruby@4.0.6 --" "$CALLS"
}

@test "test and lint: a failure is a row, the failed tests and the log on stderr, exit 1" {
  gems_repo
  cd "$HOME/repo"
  FAIL_GEM=two run --separate-stderr "$CNFS" test
  [ "$status" -eq 1 ]
  [[ "${lines[1]}" == "two"$'\t'"failed"$'\t'"3 runs, 6 assertions, 1 failures, 0 errors, 0 skips"$'\t'"-"$'\t'[0-9]*.[0-9]s ]]
  [[ "$stderr" == *"two: tests failed (~/.local/state/anfs/tools/cnfs/test/two.test.log)"* ]]
  [[ "$stderr" == *"rails test test/models/x_test.rb:12"* ]]
  FAIL_GEM=one run --separate-stderr "$CNFS" lint one
  [ "$status" -eq 1 ]
  [[ "$output" == "one"$'\t'"failed"$'\t'"-"$'\t'"2 offenses"$'\t'[0-9]*.[0-9]s ]]
  ! grep -q 'rake test' <(grep "in one" "$CALLS" | tail -n 1)
  # bin/rubocop when the gem has one
  mkdir -p one/bin
  printf '#!/usr/bin/env bash\necho "bin/rubocop RUBYLIB=${RUBYLIB-unset}" >> "$CALLS"\necho "1 file inspected, no offenses detected"\n' > one/bin/rubocop
  chmod +x one/bin/rubocop
  run --separate-stderr "$CNFS" lint one
  [ "$status" -eq 0 ]
  grep -qx "bin/rubocop RUBYLIB=unset" "$CALLS"
}

@test "test: a TIME column, and the totals after the table (stderr piped or --json, stdout aligned, --summary alone)" {
  gems_repo
  stub bundle <<'EOF2'
g="${PWD##*/}"
case "$2" in
  rake)
    if [[ "$g" == two ]]; then printf 'rails test test/x_test.rb:1\n5 runs, 9 assertions, 1 failures, 0 errors, 2 skips\n'; exit 1; fi
    echo "3 runs, 6 assertions, 0 failures, 0 errors, 1 skips" ;;
  rubocop) echo "9 files inspected, 2 offenses detected"; exit 1 ;;
esac
EOF2
  cd "$HOME/repo"
  run --separate-stderr "$CNFS" test
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 2 ]
  [[ "$stderr" == *"Total: 2 gems, 8 examples, 1 failure, 3 pending; 1 failed, in "[0-9]*.[0-9]s* ]]
  [[ "$stderr" != *offense* ]]
  # With RuboCop: its offenses too
  run --separate-stderr "$CNFS" test -r
  [[ "$stderr" == *"Total: 2 gems, 8 examples, 1 failure, 3 pending, 4 offenses; 2 failed, in "* ]]
  # lint: gems and offenses only
  run --separate-stderr "$CNFS" lint one
  [[ "$stderr" == *"Total: 1 gem, 2 offenses; 1 failed, in "* ]]
  [[ "$stderr" != *example* ]]
  # -q: no totals piped
  run --separate-stderr "$CNFS" -q test one
  [[ "$stderr" != *Total:* ]]
  # On a terminal (aligned): the header has TIME, the totals follow the table on stdout
  _ANFS_TABLE=aligned run --separate-stderr "$CNFS" test
  [[ "${lines[0]}" == "GEM "*" STATUS "*" SPECS "*" LINT "*" TIME" ]]
  [[ "${lines[3]}" == "Total: 2 gems, 8 examples, 1 failure, 3 pending; 1 failed, in "* ]]
  [[ "$stderr" != *Total:* ]]
  # --json: one document, the rows' array (time added); the totals line on stderr
  _ANFS_TABLE= run --separate-stderr "$CNFS" test --json
  [ "${#lines[@]}" -eq 1 ]
  [[ "${lines[0]}" == '[{"gem":"one","status":"passed","specs":"3 runs, 6 assertions, 0 failures, 0 errors, 1 skips","lint":null,"time":"'* ]]
  [[ "$stderr" == *"Total: 2 gems, 8 examples, 1 failure, 3 pending; 1 failed, in "* ]]
  # --summary: the totals alone on stdout; with --json one object
  run --separate-stderr "$CNFS" test --summary
  [ "$status" -eq 1 ]
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" == "Total: 2 gems, 8 examples, 1 failure, 3 pending; 1 failed, in "* ]]
  [[ "$stderr" != *Total:* ]]
  _ANFS_TABLE= run --separate-stderr "$CNFS" test --summary --json
  [ "${#lines[@]}" -eq 1 ]
  [[ "$output" =~ ^\{\"gems\":2,\"failed\":1,\"examples\":8,\"failures\":1,\"pending\":3,\"errors\":0,\"offenses\":null,\"seconds\":[0-9]+\.[0-9]\}$ ]]
  _ANFS_TABLE= run --separate-stderr "$CNFS" lint --summary --json
  [[ "$output" =~ \"examples\":null.*\"offenses\":4 ]]
  if command -v ruby >/dev/null 2>&1; then
    _ANFS_TABLE= "$CNFS" test --json 2>/dev/null | ruby -rjson -e 'exit JSON.parse(STDIN.read).is_a?(Array)'
  fi
}

@test "test takes --color WHEN after the command, as its help lists it" {
  gems_repo
  cd "$HOME/repo"
  run --separate-stderr "$CNFS" test one --color never
  [ "$status" -eq 0 ]
  [[ "$output" == "one"$'\t'"passed"* ]]
  run --separate-stderr "$CNFS" test --color=never one
  [ "$status" -eq 0 ]
  run "$CNFS" test one --color sometimes
  [ "$status" -eq 64 ]
}

@test "test: bin/rails test when the gem has one, else rake test; failures and errors counted" {
  gems_repo
  stub bundle <<'EOF2'
g="${PWD##*/}"
echo "bundle $* in $g" >> "$CALLS"
case "$g" in
  one) echo "3 runs, 6 assertions, 0 failures, 0 errors, 1 skips" ;;
  *) echo "4 runs, 9 assertions, 0 failures, 0 errors, 1 skips" ;;
esac
EOF2
  cd "$HOME/repo"
  run --separate-stderr "$CNFS" test
  [ "$status" -eq 0 ]
  [[ "${lines[1]}" == "two"$'\t'"passed"$'\t'"4 runs, 9 assertions, 0 failures, 0 errors, 1 skips"$'\t'"-"$'\t'* ]]
  grep -qx "bundle exec rake test in two" "$CALLS"
  [[ "$stderr" == *"Total: 2 gems, 7 examples, 0 failures, 2 pending, in "* ]]
  [ -f "$XDG_STATE_HOME/anfs/tools/cnfs/test/two.test.log" ]
  # bin/rails test when there is one; a failure and an error are counted, the failed tests said
  mkdir -p two/bin
  printf '#!/usr/bin/env bash\necho "bin/rails $*" >> "$CALLS"\necho "rails test test/models/x_test.rb:7"\necho "4 runs, 9 assertions, 1 failures, 1 errors, 0 skips"\nexit 1\n' > two/bin/rails
  chmod +x two/bin/rails
  run --separate-stderr "$CNFS" test two
  [ "$status" -eq 1 ]
  grep -qx "bin/rails test" "$CALLS"
  [[ "$output" == "two"$'\t'"failed"$'\t'"4 runs, 9 assertions, 1 failures, 1 errors, 0 skips"* ]]
  [[ "$stderr" == *"two: tests failed"* && "$stderr" == *"rails test test/models/x_test.rb:7"* ]]
  [[ "$stderr" == *"Total: 1 gem, 4 examples, 1 failure, 0 pending, 1 error; 1 failed, in "* ]]
}

@test "test: a gem on RSpec (.rspec, or a spec/**/*_spec.rb) fails, not run: convert it to Minitest" {
  gems_repo
  cd "$HOME/repo"
  touch two/.rspec
  run --separate-stderr "$CNFS" test
  [ "$status" -eq 1 ]
  [[ "${lines[0]}" == "one"$'\t'"passed"* ]]
  [[ "${lines[1]}" == "two"$'\t'"failed"$'\t'"RSpec: not supported"$'\t'"-"$'\t'* ]]
  [[ "$stderr" == *"two: RSpec is not supported (.rspec or spec/**/*_spec.rb); convert it to Minitest (partitia support D10)"* ]]
  ! grep -q "in two" "$CALLS"
  ! grep -q rspec "$CALLS"
  # A spec file alone, with no .rspec, is RSpec too
  rm two/.rspec
  mkdir -p two/spec/models && touch two/spec/models/x_spec.rb
  run --separate-stderr "$CNFS" test two
  [ "$status" -eq 1 ]
  [[ "$output" == "two"$'\t'"failed"$'\t'"RSpec: not supported"* ]]
}

@test "test: a leftover spec/ of logs or a database is not RSpec; the gem's Minitest runs" {
  gems_repo
  cd "$HOME/repo"
  mkdir -p two/spec/dummy/log two/spec/dummy/db
  touch two/spec/dummy/log/test.log two/spec/dummy/db/test.sqlite3
  run --separate-stderr "$CNFS" test two
  [ "$status" -eq 0 ]
  [[ "$output" == "two"$'\t'"passed"$'\t'"3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"* ]]
  grep -qx "bundle exec rake test in two RUBYLIB=unset" "$CALLS"
  ! grep -q rspec "$CALLS"
}

@test "test in a repo of apps (the testbed): its apps, or the app you are in" {
  ci_repo
  rm -f "$HOME/repo/.github/workflows/ci.yml"
  local a
  for a in chat multi; do
    mkdir -p "$HOME/repo/$a/config" "$HOME/repo/$a/test/models"
    touch "$HOME/repo/$a/Gemfile" "$HOME/repo/$a/config/application.rb"
  done
  mkdir -p "$HOME/repo/docs"
  stub bundle <<'EOF2'
echo "bundle $* in ${PWD##*/}" >> "$CALLS"
echo "2 runs, 4 assertions, 0 failures, 0 errors, 0 skips"
EOF2
  cd "$HOME/repo"
  run --separate-stderr "$CNFS" test
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "chat"$'\t'"passed"* && "${lines[1]}" == "multi"$'\t'"passed"* ]]
  [ "${#lines[@]}" -eq 2 ]
  cd multi/test/models
  : > "$CALLS"
  run --separate-stderr "$CNFS" test
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bundle exec rake test in multi" ]
  run --separate-stderr "$CNFS" test chat
  [[ "$output" == "chat"$'\t'"passed"* ]]
}

@test "test takes gems from the repo, else the catalog by name; one that is neither is a usage error" {
  gems_repo
  mkdir -p "$HOME/src/appwork-crm/test" "$HOME/gems"
  touch "$HOME/src/appwork-crm/appwork-crm.gemspec"
  ln -s "$HOME/src/appwork-crm" "$HOME/gems/appwork-crm"
  export RUBY_LOCAL_GEMS_HOME="$HOME/gems"
  cd "$HOME/repo"
  run --separate-stderr "$CNFS" test 't*' crm
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "two"$'\t'"passed"$'\t'"3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"$'\t'"-"$'\t'[0-9]*.[0-9]s ]]
  [[ "${lines[1]}" == "appwork-crm"$'\t'"passed"$'\t'"3 runs, 6 assertions, 0 failures, 0 errors, 0 skips"$'\t'"-"$'\t'[0-9]*.[0-9]s ]]
  run "$CNFS" test nope
  [ "$status" -eq 64 ]
  [[ "$output" == *"nope names no gem here (one two) nor in the catalog"* ]]
  # A gem with no test/ is said, not failed
  rmdir one/test
  run --separate-stderr "$CNFS" test one
  [ "$status" -eq 0 ]
  [[ "$output" == "one"$'\t'"passed"$'\t'"no test/"$'\t'"-"$'\t'[0-9]*.[0-9]s ]]
}


# An app at $HOME/web whose bin/rails serves by sleeping (recording how it was run) and answers
# bootstrap; curl answers 200 unless $CURL_CODE says otherwise
web_app() {
  mkdir -p "$HOME/web/config" "$HOME/web/bin"
  touch "$HOME/web/config/application.rb"
  cat > "$HOME/web/bin/rails" <<'EOF2'
#!/usr/bin/env bash
case "$1" in
  server) echo "$* PIDFILE=${PIDFILE##*/}" >> "$CALLS"; [[ -z "${SERVER_DIES:-}" ]] || exit 3; exec sleep 30 ;;
  partitia:iam:bootstrap) echo "bootstrap $*" >> "$CALLS"; echo ROOT=claimed ;;
  *) echo "bin/rails $*" >> "$CALLS" ;;
esac
EOF2
  chmod +x "$HOME/web/bin/rails"
  stub curl <<'EOF2'
printf '%s' "${CURL_CODE:-200}"
EOF2
  export CNFS_PORT=4310
}

@test "up -d serves in the background on a free port, waits, and ps, logs and down know it" {
  web_app
  cd "$HOME/web"
  run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 0 ]
  [ "$output" = "http://localhost:4310" ]
  local i
  for (( i = 0; i < 50; i++ )); do [ -s "$CALLS" ] && break; sleep 0.1; done
  grep -q "^server -b 0.0.0.0 -p 4310 PIDFILE=web-[0-9]*.pid$" "$CALLS"
  run "$CNFS" ps
  echo "$output"
  [[ "$output" == "web"$'\t'"running"$'\t'"4310"$'\t'*$'\t'"http://localhost:4310"$'\t'"~/web" ]]
  local pid
  pid="$(cut -f4 <<< "$output")"
  kill -0 "$pid"
  # Again: it says where it is, and starts nothing
  run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"web is already up: http://localhost:4310"* ]]
  [ "$(grep -c '^server' "$CALLS")" -eq 1 ]
  # bootstrap uses the port up took
  run --separate-stderr "$CNFS" bootstrap
  grep -qx "bootstrap partitia:iam:bootstrap URL=http://localhost:4310" "$CALLS"
  stub tail <<'EOF2'
echo "tail $*" >> "$CALLS"
EOF2
  run "$CNFS" logs -f
  grep -q "^tail -n 100 -F .*/cnfs/servers/web-[0-9]*.log$" "$CALLS"
  # down stops its process group, and the record goes
  cd "$HOME"
  run --separate-stderr "$CNFS" down --all
  [ "$status" -eq 0 ]
  ! kill -0 "$pid" 2>/dev/null
  run --separate-stderr "$CNFS" ps
  [ -z "$output" ]
  [[ "$stderr" == *"No server of cnfs's is up"* ]]
}

@test "up brings the app's services up and binds them for its port first; down leaves them, --services stops them" {
  web_app
  printf 'module Web\nend\n' > "$HOME/web/config/application.rb"
  mkdir -p "$HOME/web/cnfs"
  printf -- '---\nservices: [authentik, glitchtip]\n' > "$HOME/web/cnfs/cnfs.yml"
  stub pcm <<'EOF2'
echo "pcm $*" >> "$CALLS.pcm"
[[ " $* " == *" ${PCM_FAIL:-none} "* ]] && exit 1
case "$1 $2" in
  "bind authentik") printf 'ISSUER=http://localhost:9000/application/o/web/\nCLIENT_ID=web\n' ;;
  "bind glitchtip") printf 'DSN=http://sekrit@localhost:8000/3\n' ;;
esac
exit 0
EOF2
  cd "$HOME/web"
  run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 0 ]
  [ "$output" = "http://localhost:4310" ]
  [ "$(cat "$CALLS.pcm")" = "pcm up authentik
pcm up glitchtip
pcm bind authentik --as cnfs/web slug=web redirect=http://localhost:4310/auth/callback
pcm bind glitchtip --as cnfs/web org=partitia project=web" ]
  [[ "$stderr" == *"authentik"*"provisioned"* && "$stderr" == *"glitchtip"*"provisioned"* ]]
  [[ "$output$stderr" != *sekrit* ]]
  : > "$CALLS.pcm"
  run --separate-stderr "$CNFS" down
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS.pcm" ]
  # --no-services leaves them alone; --services stops them, their bindings kept
  run --separate-stderr "$CNFS" up -d --no-services
  [ "$status" -eq 0 ]
  [ ! -s "$CALLS.pcm" ]
  run --separate-stderr "$CNFS" down --services
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS.pcm")" = "pcm down authentik
pcm down glitchtip" ]
  # A service that does not come up stops up: nothing served
  : > "$CALLS"
  PCM_FAIL=glitchtip run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"pcm up glitchtip failed"* ]]
  ! grep -q '^server' "$CALLS"
}

@test "up on an IP serves its sslip.io name: the URL, and Rails' development hosts let it and its subdomains in" {
  web_app
  cd "$HOME/web"
  cat > bin/rails <<'EOF2'
#!/usr/bin/env bash
[[ "$1" != server ]] || { echo "server RAILS_DEVELOPMENT_HOSTS=${RAILS_DEVELOPMENT_HOSTS-unset}" >> "$CALLS"; exec sleep 30; }
EOF2
  CNFS_HOST=172.31.16.185 RAILS_DEVELOPMENT_HOSTS=.example.org run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 0 ]
  [ "$output" = "http://172-31-16-185.sslip.io:4310" ]
  local i
  for (( i = 0; i < 50; i++ )); do [ -s "$CALLS" ] && break; sleep 0.1; done
  grep -qx "server RAILS_DEVELOPMENT_HOSTS=.example.org,.172-31-16-185.sslip.io" "$CALLS"
  CNFS_HOST=172.31.16.185 run "$CNFS" ps
  [[ "$output" == *$'\t'"http://172-31-16-185.sslip.io:4310"$'\t'* ]]
  "$CNFS" down
  # localhost (and a bare IP) need no development host
  : > "$CALLS"
  run --separate-stderr "$CNFS" up -d
  for (( i = 0; i < 50; i++ )); do [ -s "$CALLS" ] && break; sleep 0.1; done
  grep -qx "server RAILS_DEVELOPMENT_HOSTS=unset" "$CALLS"
  "$CNFS" down
}

@test "up -d takes the next port past one its other server holds; a server that dies is said" {
  web_app
  cp -R "$HOME/web" "$HOME/two"
  cd "$HOME/web"
  run --separate-stderr "$CNFS" up -d
  [ "$output" = "http://localhost:4310" ]
  cd "$HOME/two"
  run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 0 ]
  [ "$output" = "http://localhost:4311" ]
  run "$CNFS" down
  [ "$status" -eq 0 ]
  run "$CNFS" down
  [[ "$output" == *"two is not up"* ]]
  cd "$HOME/web"
  "$CNFS" down
  # It exits before it answers: the log's tail and exit 1
  CURL_CODE=000 SERVER_DIES=1 run --separate-stderr "$CNFS" up -d
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"web exited before it answered"* ]]
  run "$CNFS" ps
  [[ "$output" == "web"$'\t'"exited"$'\t'* ]]
}

@test "up takes an engine by name (its dummy) or an app in CNFS_APPS_HOME, from anywhere" {
  web_app
  engine
  cp "$HOME/web/bin/rails" "$HOME/eng/test/dummy/bin-rails"
  mkdir -p "$HOME/eng/test/dummy/bin" && mv "$HOME/eng/test/dummy/bin-rails" "$HOME/eng/test/dummy/bin/rails"
  touch "$HOME/eng/appwork-eng.gemspec"
  mkdir -p "$HOME/gems" && ln -s "$HOME/eng" "$HOME/gems/appwork-eng"
  export RUBY_LOCAL_GEMS_HOME="$HOME/gems" CNFS_APPS_HOME="$HOME/apps"
  cd "$HOME"
  run --separate-stderr "$CNFS" up -d eng
  echo "$stderr"
  [ "$status" -eq 0 ]
  run "$CNFS" ps --columns=app,dir
  [ "$output" = "eng"$'\t'"~/eng/test/dummy" ]
  "$CNFS" down eng
  mv "$HOME/web" "$HOME/apps/web"
  run --separate-stderr "$CNFS" up -d web
  [ "$status" -eq 0 ]
  "$CNFS" down web
  run "$CNFS" up nope
  [ "$status" -eq 1 ]
  [[ "$output" == *"no app nope in ~/apps, nor an engine of that name"* ]]
}


# web_app with partitia-dev in its bundle; bin/rails records the task and what database it is on
db_app() {
  web_app
  printf '    partitia-dev (0.1.0)\n' > "$HOME/web/Gemfile.lock"
  cat > "$HOME/web/bin/rails" <<'EOF2'
#!/usr/bin/env bash
echo "$* RAILS_ENV=$RAILS_ENV SKIP_TEST_DATABASE=$SKIP_TEST_DATABASE SCRATCH=${SCRATCH:-} DATABASE_URL=${DATABASE_URL:-}" >> "$CALLS"
[[ "$1" != partitia:dev:scratch ]] || { mkdir -p "${SCRATCH%/*}"; touch "$SCRATCH"; }
EOF2
  chmod +x "$HOME/web/bin/rails"
  mkdir -p "$HOME/web/storage"
  touch "$HOME/web/storage/development.sqlite3"
  # lsof: $HOLDER has the file open
  stub lsof <<'EOF2'
[[ -n "${HOLDER:-}" ]] && echo "$HOLDER"
exit 0
EOF2
}

@test "db reset runs partitia:dev:reset in development, and refuses while a process has the file open" {
  db_app
  cd "$HOME/web"
  run --separate-stderr "$CNFS" db reset
  [ "$status" -eq 0 ]
  grep -qx "partitia:dev:reset RAILS_ENV=development SKIP_TEST_DATABASE=true SCRATCH= DATABASE_URL=" "$CALLS"
  : > "$CALLS"
  sleep 30 & local holder=$!
  HOLDER=$holder run --separate-stderr "$CNFS" db reset
  kill "$holder"
  [ "$status" -eq 75 ]
  [[ "$stderr" == *"pid $holder sleep 30"* ]]
  [[ "$stderr" == *"~/web/storage/development.sqlite3 is open in the processes above: stop them first (cnfs down web)"* ]]
  [ ! -s "$CALLS" ]
}

@test "--scratch refuses a multi-tenant app before anything runs in it" {
  db_app
  printf 'development:\n  global:\n    database: storage/development.sqlite3\n  tenant:\n    tenanted: true\n' > "$HOME/web/config/database.yml"
  cd "$HOME/web"
  for c in "db reset" "db migrate" seed console "up -d"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$CNFS" $c --scratch
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"--scratch: web is multi-tenant"* ]]
  done
  [ ! -s "$CALLS" ]
}

@test "db --scratch works on tmp/cnfs/development.sqlite3, made by partitia:dev:scratch" {
  db_app
  cd "$HOME/web"
  run --separate-stderr "$CNFS" db reset --scratch
  [ "$status" -eq 0 ]
  local s="$HOME/web/tmp/cnfs/development.sqlite3"
  [ "$(sed -n 1p "$CALLS")" = "partitia:dev:scratch RAILS_ENV=development SKIP_TEST_DATABASE=true SCRATCH=$s DATABASE_URL=" ]
  [ "$(sed -n 2p "$CALLS")" = "partitia:dev:reset RAILS_ENV=development SKIP_TEST_DATABASE=true SCRATCH= DATABASE_URL=sqlite3:$s" ]
  : > "$CALLS"
  run --separate-stderr "$CNFS" db migrate --scratch
  [ "$(sed -n 2p "$CALLS")" = "db:migrate RAILS_ENV=development SKIP_TEST_DATABASE=true SCRATCH= DATABASE_URL=sqlite3:$s" ]
  : > "$CALLS"
  run --separate-stderr "$CNFS" db schema
  [ "$(cat "$CALLS")" = "partitia:dev:schema RAILS_ENV=development SKIP_TEST_DATABASE=true SCRATCH= DATABASE_URL=" ]
  # up --scratch: migrated first, then served on the copy
  : > "$CALLS"
  run --separate-stderr "$CNFS" up -d --scratch
  [ "$status" -eq 0 ]
  grep -qx "db:migrate RAILS_ENV=development SKIP_TEST_DATABASE=true SCRATCH= DATABASE_URL=sqlite3:$s" "$CALLS"
  local i
  for (( i = 0; i < 50; i++ )); do grep -q '^server' "$CALLS" && break; sleep 0.1; done
  grep -q "^server -b 0.0.0.0 -p 4310 .*DATABASE_URL=sqlite3:$s" "$CALLS"
  "$CNFS" down
}

# db_app with partitia-support too and a seed set; bin/rails partitia:seed prints the loader's
# counts, and SIGN_IN's people as partitia:seed:sign_in lines
seed_app() {
  db_app
  printf '    partitia-dev (0.1.0)\n    partitia-support (0.1.0)\n' > "$HOME/web/Gemfile.lock"
  cat > "$HOME/web/bin/rails" <<'EOF2'
#!/usr/bin/env bash
echo "$* RAILS_ENV=$RAILS_ENV DATABASE_URL=${DATABASE_URL:-}${SEED_SET:+ SEED_SET=$SEED_SET}" >> "$CALLS"
if [[ " $* " == *" partitia:seed "* ]]; then
  echo "booting noise"
  echo "people: 2 created, 0 updated, 0 unchanged"
  for p in ${SIGN_IN:-}; do printf 'partitia:seed:sign_in\t%s\t%s@example.com\n' "$p" "$p"; done
fi
EOF2
  chmod +x "$HOME/web/bin/rails"
  mkdir -p "$HOME/web/db/seeds/default" "$HOME/sets/lgat"
  touch "$HOME/web/db/seeds/default/seed.yml" "$HOME/sets/lgat/seed.yml"
}

@test "seed loads the app's seed set: cnfs.yml's seeds:, else cnfs/seeds, else db/seeds/default" {
  seed_app
  cd "$HOME/web"
  run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qx "db:prepare partitia:seed RAILS_ENV=development DATABASE_URL= SEED_SET=$HOME/web/db/seeds/default" "$CALLS"
  [[ "$stderr" == *"people: 2 created, 0 updated, 0 unchanged"* ]]
  [[ "$stderr" != *"booting noise"* ]]
  : > "$CALLS"
  mkdir -p "$HOME/web/cnfs/seeds"
  touch "$HOME/web/cnfs/seeds/seed.yml"
  run --separate-stderr "$CNFS" seed
  grep -qx "db:prepare partitia:seed RAILS_ENV=development DATABASE_URL= SEED_SET=$HOME/web/cnfs/seeds" "$CALLS"
  : > "$CALLS"
  printf 'services: []\nseeds: ../../sets/lgat  # LGAT'"'"'s\n' > "$HOME/web/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qx "db:prepare partitia:seed RAILS_ENV=development DATABASE_URL= SEED_SET=$HOME/sets/lgat" "$CALLS"
  # A path rake would split, and one from home
  mkdir -p "$HOME/sets/s,x [1]"
  touch "$HOME/sets/s,x [1]/seed.yml"
  printf 'seeds: "../../sets/s,x [1]"\n' > "$HOME/web/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qxF "db:prepare partitia:seed RAILS_ENV=development DATABASE_URL= SEED_SET=$HOME/sets/s,x [1]" "$CALLS"
  : > "$CALLS"
  printf 'seeds: ~/sets/lgat\n' > "$HOME/web/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qx "db:prepare partitia:seed RAILS_ENV=development DATABASE_URL= SEED_SET=$HOME/sets/lgat" "$CALLS"
  printf 'seeds: nowhere\n' > "$HOME/web/cnfs/cnfs.yml"
  run --separate-stderr "$CNFS" seed
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no seed set at ~/web/cnfs/nowhere"* ]]
  # Nothing is dropped for a set that is not there
  : > "$CALLS"
  run --separate-stderr "$CNFS" db reset --seed
  [ "$status" -eq 1 ]
  ! grep -q 'partitia:dev:reset' "$CALLS"
}

@test "seed runs db:seed for a recipe's Ruby seeds in cnfs/seeds; a seed set there wins" {
  seed_app
  cd "$HOME/web"
  mkdir -p cnfs/seeds
  touch cnfs/seeds/web-seeds.rb
  run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qx "db:prepare db:seed RAILS_ENV=development DATABASE_URL=" "$CALLS"
  ! grep -q 'partitia:seed' "$CALLS"
  touch cnfs/seeds/seed.yml
  run --separate-stderr "$CNFS" seed
  grep -q "partitia:seed .*SEED_SET=$HOME/web/cnfs/seeds$" "$CALLS"
}

@test "seed: who signs in gets an authentik user, through pcm bind, its refusal said" {
  seed_app
  cd "$HOME/web"
  printf 'module Web\n  class Application\n  end\nend\n' > "$HOME/web/config/application.rb"
  stub pcm <<'EOF2'
echo "pcm $*" >> "$CALLS"
EOF2
  SIGN_IN="yann beth" run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qx "pcm bind authentik --as cnfs/web slug=web user=yann@example.com,beth@example.com" "$CALLS"
  # A hook that refuses is an error, not a note
  stub pcm <<'EOF2'
echo '{"error":"no such setting","field":"user","code":"unknown"}' >&2; exit 64
EOF2
  SIGN_IN="yann" run --separate-stderr "$CNFS" seed
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"pcm: no such setting (user: unknown)"*"pcm bind authentik (users) exited 64"* ]]
}

@test "seed and services name an app's authentik client alike: CRMApp is crm-app" {
  seed_app
  cd "$HOME/web"
  mkdir -p "$HOME/web/cnfs"
  printf -- '---\nservices: [authentik]\n' > "$HOME/web/cnfs/cnfs.yml"
  stub pcm <<'EOF2'
echo "pcm $*" >> "$CALLS"
EOF2
  printf 'module CRMApp\n  class Application\n  end\nend\n' > "$HOME/web/config/application.rb"
  SIGN_IN=yann run --separate-stderr "$CNFS" seed
  [ "$status" -eq 0 ]
  grep -qx "pcm bind authentik --as cnfs/crm-app slug=crm-app user=yann@example.com" "$CALLS"
  run --separate-stderr "$CNFS" services
  grep -q "^pcm bind authentik --as cnfs/crm-app slug=crm-app redirect=" "$CALLS"
}

@test "db reset --seed resets, then loads the seed set; seed needs partitia-support" {
  seed_app
  cd "$HOME/web"
  run --separate-stderr "$CNFS" db reset --seed
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$CALLS")" = "partitia:dev:reset RAILS_ENV=development DATABASE_URL=" ]
  [ "$(sed -n 2p "$CALLS")" = "db:prepare partitia:seed RAILS_ENV=development DATABASE_URL= SEED_SET=$HOME/web/db/seeds/default" ]
  printf '    partitia-dev (0.1.0)\n' > "$HOME/web/Gemfile.lock"
  run "$CNFS" seed
  [ "$status" -eq 69 ]
  [[ "$output" == *"partitia-support is not in web's bundle"* ]]
}

@test "db needs partitia-dev in the bundle" {
  db_app
  : > "$HOME/web/Gemfile.lock"
  cd "$HOME/web"
  run "$CNFS" db reset
  [ "$status" -eq 69 ]
  [[ "$output" == *"partitia-dev is not in web's bundle"* ]]
}

@test "ls lists the catalog's engines by layer beside the apps; --layer filters" {
  command -v ruby >/dev/null || skip "no ruby"
  catalog_home
  mkdir -p "$HOME/apps/demo/config"
  touch "$HOME/apps/demo/config/application.rb"
  export CNFS_APPS_HOME="$HOME/apps"
  run "$CNFS" ls
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 5 ]
  [ "${lines[0]}" = "appwork-odd"$'\t'"uncatalogued"$'\t'"appwork"$'\t'"-"$'\t'"~/src/appwork-odd" ]
  [ "${lines[4]}" = "demo"$'\t'"created"$'\t'"apps"$'\t'"-"$'\t'"~/apps/demo" ]
  run "$CNFS" ls --layer partitia --columns=name
  [ "$output" = "partitia-support"$'\n'"partitia-tenanted" ]
  run "$CNFS" ls --layer=apps --columns=name
  [ "$output" = "demo" ]
}

# An engine "eng" in the catalog with a dummy; bin/rails, bin/rake and bundle record where they ran
pass_engine() {
  engine
  mkdir -p "$HOME/eng/test/dummy/bin" "$HOME/gems"
  touch "$HOME/eng/appwork-eng.gemspec" "$HOME/eng/Gemfile"
  ln -s "$HOME/eng" "$HOME/gems/appwork-eng"
  export RUBY_LOCAL_GEMS_HOME="$HOME/gems" RUBYLIB=/person
  local t
  for t in rails rake; do
    printf '#!/usr/bin/env bash\necho "bin/%s $* in $PWD RUBYLIB=${RUBYLIB-unset}" >> "$CALLS"\n' "$t" > "$HOME/eng/test/dummy/bin/$t"
    chmod +x "$HOME/eng/test/dummy/bin/$t"
  done
  stub bundle <<'EOF2'
echo "bundle $* in $PWD RUBYLIB=${RUBYLIB-unset}" >> "$CALLS"
EOF2
}

@test "rails, rake and bundle pass through in the target's dummy or gem dir, RUBYLIB unset" {
  pass_engine
  cd "$HOME"
  run "$CNFS" rails eng -- routes -g x
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bin/rails routes -g x in $HOME/eng/test/dummy RUBYLIB=unset" ]
  : > "$CALLS"
  run "$CNFS" rake eng -- -T
  [ "$(cat "$CALLS")" = "bin/rake -T in $HOME/eng/test/dummy RUBYLIB=unset" ]
  : > "$CALLS"
  run "$CNFS" bundle appwork-eng -- exec rake test TESTOPTS=-v
  [ "$(cat "$CALLS")" = "bundle exec rake test TESTOPTS=-v in $HOME/eng RUBYLIB=unset" ]
  # Without a target: where you are; without --, a first word that names one is it
  cd "$HOME/eng/lib/eng"
  : > "$CALLS"
  run "$CNFS" rails -- about
  [ "$(cat "$CALLS")" = "bin/rails about in $HOME/eng/test/dummy RUBYLIB=unset" ]
  : > "$CALLS"
  run "$CNFS" bundle outdated
  [ "$(cat "$CALLS")" = "bundle outdated in $HOME/eng RUBYLIB=unset" ]
  : > "$CALLS"
  cd "$HOME"
  run "$CNFS" rails eng db:migrate
  [ "$(cat "$CALLS")" = "bin/rails db:migrate in $HOME/eng/test/dummy RUBYLIB=unset" ]
  run "$CNFS" rails eng other -- x
  [ "$status" -eq 64 ]
}

@test "ci: a sibling the workflow checks out is the catalog's checkout of it, cloned; a worktree is cloned" {
  ci_repo
  cat >> "$HOME/repo/.github/workflows/ci.yml" <<'EOF2'
  BUNDLE_FROZEN: "false"
    steps:
      - name: Checkout partitia
        uses: actions/checkout@v6
        with:
          repository: cnfs-io/partitia
          path: .partitia
EOF2
  git -C "$HOME/repo" -c user.email=t@t -c user.name=t commit -qam sibling
  mkdir -p "$HOME/partitia/support" "$HOME/gems"
  touch "$HOME/partitia/support/partitia-support.gemspec"
  git -C "$HOME/partitia" init -q
  git -C "$HOME/partitia" -c user.email=t@t -c user.name=t add -A
  git -C "$HOME/partitia" -c user.email=t@t -c user.name=t commit -qm init
  ln -s "$HOME/partitia/support" "$HOME/gems/partitia-support"
  export RUBY_LOCAL_GEMS_HOME="$HOME/gems"
  stub pcm <<'EOF2'
echo "pcm $* src=$RUBY_CI_SRC sibling=$RUBY_CI_SIBLING at=$RUBY_CI_SIBLING_PATH frozen=$RUBY_CI_BUNDLE_FROZEN" >> "$CALLS"
[[ -f "$RUBY_CI_SIBLING/support/partitia-support.gemspec" ]] || exit 9
printf 'one\tpassed\t-\t-\n'
EOF2
  cd "$HOME/repo"
  run --separate-stderr "$CNFS" ci one
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "pcm run cnfs/ruby-ci -- ruby-ci one src=$HOME/repo sibling=$XDG_CACHE_HOME/anfs/tools/cnfs/ci/partitia at=.partitia frozen=false" ]
  [[ "$stderr" == *"With partitia at .partitia: ~/partitia, committed"* ]]
  # A worktree: its committed work, cloned where the container can read it
  git -C "$HOME/repo" worktree add -q "$HOME/wt" -b wt
  cd "$HOME/wt"
  : > "$CALLS"
  run --separate-stderr "$CNFS" ci one
  [ "$status" -eq 0 ]
  grep -q "src=$XDG_CACHE_HOME/anfs/tools/cnfs/ci/wt " "$CALLS"
  [ -d "$XDG_CACHE_HOME/anfs/tools/cnfs/ci/wt/.git" ]
  # No catalog checkout of it: said
  RUBY_LOCAL_GEMS_HOME="$HOME/none" run "$CNFS" ci one
  [ "$status" -eq 1 ]
  [[ "$output" == *"the workflow checks out partitia, and no catalog engine's repo is it"* ]]
}

@test "check: the family's rules (no JavaScript, no default_scope, SQLite, migrations registered) and an app's" {
  check_repo
  cd "$HOME/eng"
  mkdir -p good/app/javascript good/app/models good/db/migrate
  touch good/app/javascript/x.js good/db/migrate/1_x.rb
  echo "  default_scope { order(:x) }" > good/app/models/thing.rb
  printf 'default:\n  adapter: postgresql\n' > good/test/dummy/config/database.yml
  echo '  spec.metadata["partitia.tables"] = "tenant"' >> good/partitia-good.gemspec
  run "$CNFS" check good
  [ "$status" -eq 1 ]
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§8 no JavaScript"$'\t'"app/javascript/x.js"* ]]
  # An installer's template is the app's: not the engine's JavaScript
  rm good/app/javascript/x.js
  mkdir -p good/lib/generators/good/install/templates
  touch good/lib/generators/good/install/templates/x_controller.js
  run "$CNFS" check good --all
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§8 no JavaScript"* ]]
  touch good/lib/generators/good/install/x.js
  run "$CNFS" check good
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§8 no JavaScript"$'\t'"lib/generators/good/install/x.js"* ]]
  rm good/lib/generators/good/install/x.js
  touch good/app/javascript/x.js
  run "$CNFS" check good
  [[ "$output" == *"good"$'\t'"fail"$'\t'"default_scope"$'\t'"app/models/thing.rb"* ]]
  [[ "$output" == *"good"$'\t'"fail"$'\t'"SQLite"* ]]
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§3 migrations registered"* ]]
  # The old form (nil on an unknown scope) fails with the new one to use; the new one passes
  printf 'default:\n  adapter: sqlite3\n  migrations_paths: <%%= Partitia::Support.migrations_paths[:primary] %%>\n' > good/test/dummy/config/database.yml
  run "$CNFS" check good --all
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§3 migrations registered"$'\t'*"migrations_paths_yaml(:scope)"* ]]
  printf 'default:\n  adapter: sqlite3\n  migrations_paths: <%%= Partitia::Support.migrations_paths_yaml(:primary) %%>\n' > good/test/dummy/config/database.yml
  run "$CNFS" check good --all
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§3 migrations registered"* ]]
  # An engine still on Partitia::Support.plugins << self is told what replaced it
  printf 'module Partitia\n  module Good\n    class Engine < ::Rails::Engine\n      Partitia::Support.plugins << self\n    end\n  end\nend\n' > good/lib/partitia/good/engine.rb
  run "$CNFS" check good
  [[ "$output" == *"good"$'\t'"fail"$'\t'"§3 registers"$'\t'"engine.rb uses Partitia::Support.plugins << self (gone): include Partitia::Support::Engine"* ]]
  # engine check is check
  run "$CNFS" engine check good
  [ "$status" -eq 1 ]
  [[ "$output" == *"default_scope"* ]]
  # An app by name: the apps layer's checks
  mkdir -p "$HOME/apps/shop/config" "$HOME/apps/shop/.git"
  touch "$HOME/apps/shop/config/application.rb"
  printf 'development:\n  adapter: sqlite3\n' > "$HOME/apps/shop/config/database.yml"
  mkdir -p "$HOME/apps/shop/cnfs"
  printf 'recipe: multi\n' > "$HOME/apps/shop/cnfs/recipe.yml"
  git -C "$HOME/apps" init -q
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" check shop --all
  [ "$status" -eq 1 ]
  [[ "$output" == *"shop"$'\t'"ok"$'\t'"SQLite"* ]]
  [[ "$output" == *"shop"$'\t'"ok"$'\t'"recipe"$'\t'"multi"* ]]
  [[ "$output" == *"shop"$'\t'"fail"$'\t'"nested git"* ]]
  [[ "$output" == *"shop"$'\t'"ok"$'\t'"cnfs.yml"$'\t'"none"* ]]
}

# cnfs.yml's text $1 as shop's, through cnfs check: its cnfs.yml row
yml_check() {
  mkdir -p "$HOME/apps/shop/config" "$HOME/apps/shop/cnfs"
  touch "$HOME/apps/shop/config/application.rb"
  printf '%b' "$1" > "$HOME/apps/shop/cnfs/cnfs.yml"
  CNFS_APPS_HOME="$HOME/apps" run "$CNFS" check shop --all --check=cnfs.yml
}

@test "check: an app's cnfs.yml against its schema; a typo, a missing or wrong value is said" {
  local y
  # What apps have today, and the new keys
  for y in '---\nservices: []\n' 'services: [authentik, telemetry]\nseeds: seeds/demo\n' 'services: authentik telemetry\n' \
    '---\n# nothing yet\n' 'deploy: {}\n' \
    'services: []\ndeploy:\n  demo: {with: kamal, host: demo.example.com}\n'; do
    yml_check "$y"
    [[ "$output" == "shop"$'\t'"ok"$'\t'"cnfs.yml"* ]] || { echo "$y: $output"; return 1; }
  done
  yml_check 'deployy: {}\n'
  [ "$status" -eq 1 ]
  [[ "$output" == *"fail"$'\t'"cnfs.yml"$'\t'*"has no key deployy (it takes "*"deploy"* ]]
  # Releasable is what promote -n finds, never a key
  yml_check 'releasable: true\n'
  [ "$status" -eq 1 ]
  [[ "$output" == *"has no key releasable"* ]]
  yml_check 'deploy:\n  demo: {with: kamal}\n'
  [ "$status" -eq 1 ]
  [[ "$output" == *"deploy.demo.host: is required"* ]]
  yml_check 'deploy:\n  demo: {host: demo.example.com}\n'
  [[ "$output" == *"deploy.demo.with: is required"* ]]
  yml_check 'deploy:\n  demo: {with: ftp, host: https://x, port: 1}\n'
  [[ "$output" == *"ftp is not one of kamal"* && "$output" == *"'https://x' is not valid"* && "$output" == *"has no key port"* ]]
  yml_check 'services: {authentik: true}\n'
  [ "$status" -eq 1 ]
}

# A recipes repo at $HOME/tb (recipes/single.yml, its app committed, its own code listed in
# single.keep), and a showcase beside it; rails new makes the app again, recording its options
recipes_repo() {
  mkdir -p "$HOME/tb/single/cnfs/seeds" "$HOME/tb/single/config" "$HOME/tb/single/lib/own" "$HOME/showcase"
  echo "templates: {}" > "$HOME/tb/single/cnfs/recipe.yml"
  echo "puts :seed" > "$HOME/tb/single/cnfs/seeds/single-seeds.rb"
  echo "services: [glitchtip]" > "$HOME/tb/single/cnfs/cnfs.yml"
  printf 'lib/own  # the app'"'"'s own code\n' > "$HOME/tb/single/cnfs/keep"
  touch "$HOME/tb/single/config/application.rb"
  echo old > "$HOME/tb/single/config/routes.rb"
  echo mine > "$HOME/tb/single/lib/own/thing.rb"
  git -C "$HOME/tb" init -q
  git -C "$HOME/tb" -c user.email=t@t -c user.name=t add -A
  git -C "$HOME/tb" -c user.email=t@t -c user.name=t commit -qm init
  stub rails <<'EOF2'
echo "rails $*${CNFS_RECIPE:+ (recipe ${CNFS_RECIPE##*/})}" >> "$CALLS"
if [[ "$1" == new ]]; then
  mkdir -p "$2/config" && touch "$2/config/application.rb" && echo new > "$2/config/routes.rb"
  # The recipe's seeds are beside it, and the template writes a cnfs/ of its own
  [[ -f "${CNFS_RECIPE%/*}/seeds/single-seeds.rb" ]] || exit 9
  mkdir -p "$2/cnfs" && echo generated > "$2/cnfs/recipe.yml" && touch "$2/cnfs/stray"
  [[ " $* " == *" --skip-git "* ]] || mkdir -p "$2/.git"
fi
EOF2
}

@test "regen makes an app again from its recipe, keeps its cnfs/ and what cnfs/keep lists, no nested git, shows the diff" {
  recipes_repo
  cd "$HOME/tb"
  run --separate-stderr "$CNFS" regen single
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new single (recipe single.yml)" ]
  [ "$output" = "single"$'\t'"regenerated"$'\t'"1 file changed, 1 insertion(+), 1 deletion(-)"$'\t'"git diff -- single" ]
  [ "$(cat single/lib/own/thing.rb)" = mine ]
  [ "$(cat single/config/routes.rb)" = new ]
  [ "$(cat single/cnfs/recipe.yml)" = "templates: {}" ]
  [ "$(cat single/cnfs/cnfs.yml)" = "services: [glitchtip]" ]
  [ ! -e single/cnfs/stray ]
  [ ! -e single/.git ]
  # Again: nothing changed since
  git -c user.email=t@t -c user.name=t commit -qam regen
  run --separate-stderr "$CNFS" regen --all
  [ "$output" = "single"$'\t'"unchanged"$'\t'"-"$'\t'"~/tb/single" ]
  run "$CNFS" regen nope
  [ "$status" -eq 64 ]
  cd "$HOME"
  run "$CNFS" regen single
  [ "$status" -eq 1 ]
}

@test "promote copies an app's committed files and its recipe to the showcase, once" {
  recipes_repo
  cd "$HOME/tb"
  echo uncommitted > single/config/routes.rb
  run --separate-stderr "$CNFS" promote single
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"single has uncommitted changes"* ]]
  [ "$(cat "$HOME/showcase/single/config/routes.rb")" = old ]
  [ -f "$HOME/showcase/single/lib/own/thing.rb" ]
  [ -f "$HOME/showcase/single/cnfs/recipe.yml" ] && [ -f "$HOME/showcase/single/cnfs/seeds/single-seeds.rb" ]
  grep -qx "commit: $(git rev-parse --short HEAD)" "$HOME/showcase/single/.promoted"
  run "$CNFS" promote single
  [ "$status" -eq 1 ]
  [[ "$output" == *"~/showcase/single is already there; -f replaces it"* ]]
  run --separate-stderr "$CNFS" promote single -f
  [ "$status" -eq 0 ]
  CNFS_SHOWCASE="$HOME/elsewhere" run "$CNFS" promote single
  [[ "$output" == *"no showcase at ~/elsewhere"* ]]
}

# An app, shop, ready in every gate, committed in $HOME/tb; $HOME/showcase a repo with a licence.
# gitleaks and bundle are stubs; bin/ci says what Rails' runner does
ready_app() {
  mkdir -p "$HOME/tb/shop/"{config,cnfs,bin,test/models} "$HOME/showcase"
  touch "$HOME/tb/shop/config/application.rb" "$HOME/tb/shop/test/models/thing_test.rb"
  printf 'services: []\ndeploy:\n  demo: {with: kamal, host: demo.example.com}\n' > "$HOME/tb/shop/cnfs/cnfs.yml"
  printf 'development:\n  adapter: sqlite3\n  database: storage/development.sqlite3\n' > "$HOME/tb/shop/config/database.yml"
  printf 'source "https://rubygems.org"\ngem "rails"\n' > "$HOME/tb/shop/Gemfile"
  printf 'GEM\n  remote: https://rubygems.org/\n  specs:\n    rails (8.1.4)\n' > "$HOME/tb/shop/Gemfile.lock"
  printf '# Shop\n\nSettings are in `~/.config/shop`. cp -r /Users/you/shop\n' > "$HOME/tb/shop/README.md"
  ci_says <<'EOF'
echo "12 runs, 30 assertions, 0 failures, 0 errors, 0 skips"
EOF
  local r
  for r in tb showcase; do
    git -C "$HOME/$r" init -q
    git -C "$HOME/$r" config user.email t@t
    git -C "$HOME/$r" config user.name t
  done
  echo "MIT License" > "$HOME/showcase/LICENSE"
  commit_in showcase
  commit_in tb
  stub gitleaks <<'EOF'
exit 0
EOF
  stub bundle <<'EOF'
echo "bundle $*" >> "$HOME/bundled"
EOF
  cd "$HOME/tb"
}

ci_says() {
  { echo '#!/usr/bin/env bash'; cat; } > "$HOME/tb/shop/bin/ci"
  chmod +x "$HOME/tb/shop/bin/ci"
}

commit_in() { git -C "$HOME/$1" add -A -f && git -C "$HOME/$1" commit -qm x; }

# promote shop -n: the row of gate $1 is status $2, its detail holding $3
gate_is() {
  run --separate-stderr "$CNFS" promote shop -n
  [[ $'\n'"$output" == *$'\n'"$1"$'\t'"$2"$'\t'*"$3"* ]] || { echo "want $1 $2 $3, got:"; echo "$output"; echo "$stderr"; return 1; }
  if [[ "$2" != ok ]]; then [ "$status" -eq 1 ] && [[ "$stderr" == *"NOT RELEASABLE: "* ]]; fi
}

@test "promote -n: a releasable app, every gate a row, exit 0; nothing written to the app or either repo" {
  ready_app
  local before after
  state() { local r; for r in tb showcase; do (cd "$HOME/$r" && find . -type f -exec cksum {} + | sort; git rev-parse HEAD); done; }
  before="$(state)"
  mkdir "$BATS_TEST_TMPDIR/tmp"
  TMPDIR="$BATS_TEST_TMPDIR/tmp" run --separate-stderr "$CNFS" promote shop -n
  [ "$status" -eq 0 ]
  [ "$(cut -f 1,2 <<< "$output" | tr '\t\n' '  ')" = "manifest ok committed ok gems ok licence ok readme ok private ok secrets ok tests ok " ]
  [[ "$output" == *"deploys to demo (kamal, demo.example.com)"* && "$output" == *"LICENSE, the showcase's"* ]]
  [[ "$output" == *"bin/ci passed in "*", 12 tests"* && "$output" == *"rubygems.org (not contacted)"* ]]
  [[ "$stderr" == *"shop  tb "*"  RELEASABLE"* ]]
  after="$(state)"
  [ "$before" = "$after" ]
  [ ! -e "$HOME/showcase/shop" ]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/tmp")" ]
  _ANFS_TABLE="" run --separate-stderr "$CNFS" promote shop -n --json
  [ "$(ruby -rjson -e 'puts JSON.parse($stdin.read).size' <<< "$output")" = 8 ]
  # The heading is above the table on a terminal
  _ANFS_TABLE=aligned run --separate-stderr "$CNFS" promote shop -n
  [[ "${lines[0]}" == "shop  tb "*"  RELEASABLE" && "${lines[1]}" == "RULE "*"STATUS"*"DETAIL" ]]
}

@test "promote -n: an app already in the showcase, from there or from the testbed; one that is nowhere is said" {
  ready_app
  mv "$HOME/tb/shop" "$HOME/showcase/shop"
  commit_in showcase
  cd "$HOME/showcase"
  gate_is licence ok "LICENSE, the showcase's"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"shop  showcase "* ]]
  cd "$HOME/tb"
  gate_is tests ok "12 tests"
  [[ "$stderr" == *"shop  showcase "* ]]
  run "$CNFS" promote nope -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"no app nope in ~/tb or the showcase ~/showcase"* ]]
  CNFS_SHOWCASE="$HOME/elsewhere" run "$CNFS" promote shop -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"no app shop in ~/tb, and no showcase repository at ~/elsewhere (CNFS_SHOWCASE)"* ]]
  cd "$HOME"
  run "$CNFS" promote shop -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"not in a git repo"*"CNFS_SHOWCASE is not set"* ]]
  CNFS_SHOWCASE="$HOME/showcase" run --separate-stderr "$CNFS" promote shop -n
  [ "$status" -eq 0 ]
  mkdir -p "$HOME/tb/new/config" && touch "$HOME/tb/new/config/application.rb"
  cd "$HOME/tb"
  run "$CNFS" promote new -n
  [ "$status" -eq 1 ]
  [[ "$output" == *"new is not committed in ~/tb"* ]]
}

@test "promote -n: manifest and committed" {
  ready_app
  echo "services: []" > shop/cnfs/cnfs.yml
  # What is not committed is not read: only said
  gate_is committed fail "1 change not committed"
  [[ "$output" == *"manifest"$'\t'"ok"* ]]
  commit_in tb
  gate_is manifest ok "deploys to nothing"
  echo "releasable: true" > shop/cnfs/cnfs.yml; commit_in tb
  gate_is manifest fail "has no key releasable"
  git rm -qf shop/cnfs/cnfs.yml; git commit -qm x
  gate_is manifest fail "no cnfs/cnfs.yml"
}

@test "promote -n: gems fails on a private address, a path, a sign-in, SSH, or a source worked out in code" {
  ready_app
  printf 'source "https://rubygems.org"\n# source "http://localhost:1"\nsource "http://localhost:9292/private" do\n  gem "partitia-ui"\nend\n' > shop/Gemfile
  printf 'GEM\n  remote: http://localhost:9292/private/\n  specs:\n    partitia-ui (0.2.0)\n    partitia-iam (0.2.0)\n\nGEM\n  remote: https://rubygems.org/\n  specs:\n    rails (8.1.4)\n' > shop/Gemfile.lock
  commit_in tb
  gate_is gems fail "2 gems from http://localhost:9292/private (a private address)"
  printf 'GEM\n  remote: https://rubygems.org/\n  specs:\n    rails (8.1.4)\n' > shop/Gemfile.lock
  local line want
  while IFS='|' read -r line want; do
    printf 'source "https://rubygems.org"\n%s\n' "$line" > shop/Gemfile
    commit_in tb
    gate_is gems fail "$want"
    [[ "$output" != *hunter2* ]]
  done <<'EOF'
gem "x", path: "../x"|1 gem from local paths
gem "x", :git => "git@github.com:a/x.git"|over SSH
gem "x", git: "https://me:hunter2@github.com/a/x"|with a sign-in in its URL
gem "x", source: "https://gems.box.ts.net"|a private address
source ENV.fetch("GEMS")|Gemfile:2 (a source worked out in code)
source "https://10.1.2.3"|https://10.1.2.3 (a private address)
EOF
  # Public: a git tag on GitHub
  printf 'source "https://rubygems.org"\ngem "partitia-ui", github: "cnfs-io/partitia", tag: "v0.2.0"\n' > shop/Gemfile
  commit_in tb
  gate_is gems ok "github.com/cnfs-io/partitia, rubygems.org"
  git rm -qf shop/Gemfile.lock; git commit -qm x
  gate_is gems fail "no Gemfile with its Gemfile.lock"
  stub ruby <<'EOF'
exit 1
EOF
  gate_is gems "not run" "could not be read"
}

@test "promote -n: licence, readme and private" {
  ready_app
  git -C "$HOME/showcase" rm -q LICENSE; git -C "$HOME/showcase" commit -qm x
  gate_is licence fail "no licence in the app or in the showcase"
  echo MIT > shop/LICENCE.md; commit_in tb
  gate_is licence ok "LICENCE.md"
  printf '# Shop\n\ncd ~/spaces/shop\n' > shop/README.md; commit_in tb
  gate_is readme fail "paths of this machine: README.md:3"
  printf '# README\n\nThis README would normally document whatever steps are necessary to get the\n' > shop/README.md; commit_in tb
  gate_is readme fail "still the one rails new writes"
  git rm -q shop/README.md; git commit -qm x
  gate_is readme fail "no README"
  echo "# Shop" > shop/README.md; commit_in tb
  gate_is private ok "no home path or tailnet name"
  printf 'a\nhost: box.some-name.ts.net\nx: https://<machine>.example.ts.net\n' > shop/config/a.yml
  echo "$HOME/x" > shop/config/b.yml
  echo "/scim/v2/Users/12 /Users/sam/x" > shop/config/c.yml
  commit_in tb
  gate_is private fail "config/a.yml:2, config/b.yml:1, config/c.yml:1"
  [[ "$output" != *some-name* ]]
  stub ruby <<'EOF'
exit 1
EOF
  gate_is private "not run" "could not be searched"
}

@test "promote -n: secrets: a finding's place and never its text; a key file by its name, unopened; not run is not ok" {
  ready_app
  stub gitleaks <<'EOF'
while [[ $# -gt 0 ]]; do case "$1" in --report-path) out="$2" ;; --redact) redact=1 ;; esac; shift; done
[[ -n "${redact:-}" ]] || exit 9
echo '[{"RuleID":"generic-api-key","File":"shop/config/x.rb","StartLine":3,"Commit":"abcdef0123","Secret":"hunter2","Match":"k=hunter2"}]' > "$out"
echo "found hunter2"
exit 3
EOF
  gate_is secrets fail "gitleaks: config/x.rb:3 (generic-api-key)"
  [[ "$output$stderr" != *hunter2* ]]
  stub gitleaks <<'EOF'
exit 1
EOF
  gate_is secrets "not run" "gitleaks failed"
  stub gitleaks <<'EOF'
[[ "$1" != git ]] || echo "INF 0 commits scanned." >&2
EOF
  gate_is secrets "not run" "gitleaks failed on the app's history"
  # A sample is no key file; a key file is, also once it is only in the history
  stub gitleaks <<'EOF'
exit 0
EOF
  echo A= > shop/.env.example; commit_in tb
  gate_is secrets ok "the committed files and 2 commits"
  echo hunter2 > shop/config/master.key; commit_in tb
  gate_is secrets fail "committed, now or in the history: config/master.key"
  git rm -qf shop/config/master.key; git commit -qm x
  gate_is secrets fail "config/master.key"
}

@test "promote -n: secrets is not run without gitleaks" {
  ready_app
  rm "$BATS_TEST_TMPDIR/bin/gitleaks"
  # A PATH without the machine's gitleaks: links to what cnfs needs
  local c d
  mkdir "$BATS_TEST_TMPDIR/few"
  for c in bash env git ruby yq awk sed grep tar gzip find sort sleep mktemp readlink dirname basename date cat cut head tail paste tr id rm mkdir chmod touch ls uname tput ps wc cp mv ln stat xargs; do
    ! d="$(type -P "$c")" || ln -s "$d" "$BATS_TEST_TMPDIR/few/$c"
  done
  local PATH="$BATS_TEST_TMPDIR/bin:$BATS_TEST_TMPDIR/few"
  gate_is secrets "not run" "gitleaks is not installed"
}

@test "promote -n: tests: bin/ci of HEAD in a copy, apart from your environment, database and containers" {
  ready_app
  # Not yours: DATABASE_URL, RAILS_MASTER_KEY; the copy is not the app's dir, and holds what is committed
  ci_says <<'EOF'
[[ -z "${DATABASE_URL:-}${RAILS_MASTER_KEY:-}${RUBYLIB:-}" && "$PWD" != "$HOME"/tb/* && ! -e stray ]] || exit 5
touch written
echo "1 runs, 1 assertions, 0 failures, 0 errors, 0 skips"
EOF
  commit_in tb
  touch shop/stray
  DATABASE_URL=x RAILS_MASTER_KEY=x RUBYLIB=/x run --separate-stderr "$CNFS" promote shop -n
  [[ "$output" == *$'\n'"tests"$'\t'"ok"$'\t'*"1 test"* ]]
  [ ! -e shop/written ]
  rm shop/stray
  ci_says <<'EOF'
echo "3 runs, 3 assertions, 1 failures, 0 errors, 0 skips"
printf '\n\033[1;31m❌ Tests: Rails failed in 1.20s\033[0m\n\033[1;31m❌ Continuous Integration failed in 2s\033[0m\n'
exit 1
EOF
  commit_in tb
  gate_is tests fail "at Tests: Rails; 3 tests ran (~/.local/state/anfs/tools/cnfs/promote/tb-shop.log)"
  ci_says <<'EOF'
true
EOF
  commit_in tb
  gate_is tests fail "ran no tests"
  ci_says <<'EOF'
podman run x || exit 1
EOF
  commit_in tb
  gate_is tests "not run" "bin/ci calls podman: a clean copy starts no containers"
  # Another database than the copy's own: not even its bundle is run
  rm "$HOME/bundled"
  printf 'default: &d\n  adapter: sqlite3\ndevelopment:\n  <<: *d\n  database: %s/dev.sqlite3\n' "$HOME" > shop/config/database.yml; commit_in tb
  gate_is tests "not run" "development may be a database outside the app"
  printf 'test:\n  adapter: postgresql\n' > shop/config/database.yml; commit_in tb
  gate_is tests "not run" "test is on a database server"
  [ ! -e "$HOME/bundled" ]
  # Production's is not bin/ci's
  printf 'test:\n  adapter: sqlite3\n  database: storage/t.sqlite3\nproduction:\n  url: <%%= ENV["DATABASE_URL"] %%>\n' > shop/config/database.yml; commit_in tb
  gate_is tests "not run" "bin/ci calls podman"
  ln -s "$HOME/showcase" shop/storage; commit_in tb
  gate_is tests "not run" "storage is a link out of the app"
}

@test "promote -n: tests: gems that do not install are not run; no tests or no bin/ci fail" {
  ready_app
  stub bundle <<'EOF'
[[ "$1" != check ]] || exit 1
echo "Retrying fetcher due to error (2/4): Bundler::HTTPError Could not fetch specs from http://me:hunter2@localhost:1/ "
exit 17
EOF
  gate_is tests "not run" "its gems do not install here: Could not fetch specs from http://localhost:1/"
  git rm -q shop/bin/ci; git commit -qm x
  gate_is tests fail "no bin/ci"
  git rm -q shop/test/models/thing_test.rb; git commit -qm x
  gate_is tests fail "no tests"
  mkdir shop/spec; touch shop/.rspec; commit_in tb
  gate_is tests fail "RSpec is not supported"
}

@test "promote without -n prints its lines as before, JSON Lines with --json" {
  ready_app
  run --separate-stderr "$CNFS" promote shop --json
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == '{"item":'* ]]
  [ -f "$HOME/showcase/shop/.promoted" ]
}

@test "console runs rails console in development in the target's app, on the scratch copy with --scratch" {
  db_app
  cd "$HOME/web"
  run --separate-stderr "$CNFS" console
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "console RAILS_ENV=development SKIP_TEST_DATABASE= SCRATCH= DATABASE_URL=" ]
  : > "$CALLS"
  run --separate-stderr "$CNFS" console --scratch -s -- --noautocomplete
  [ "$status" -eq 0 ]
  [ -f tmp/cnfs/development.sqlite3 ]
  [ "$(sed -n '$p' "$CALLS")" = "console --sandbox --noautocomplete RAILS_ENV=development SKIP_TEST_DATABASE= SCRATCH= DATABASE_URL=sqlite3:$HOME/web/tmp/cnfs/development.sqlite3" ]
  [[ "$stderr" == *"On ~/web/tmp/cnfs/development.sqlite3"* ]]
}

@test "cd without the shell function prints what path does" {
  engine
  cd "$HOME/eng/lib/eng"
  run "$CNFS" cd
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/eng/test/dummy" ]
}

# pcm, curl and bundle for cnfs gems: pcm up makes gemstash healthy (curl answers its /health),
# down stops it; bundle keeps the global mirror in a file; gemstash authorize prints a key
gems_stubs() {
  stub pcm <<'EOF'
echo "pcm $*" >> "$CALLS"
case "$1" in
  up) [[ -z "${PCM_UP_FAILS:-}" ]] || exit 1; touch "$HOME/.healthy" ;;
  down) rm -f "$HOME/.healthy" ;;
  ls) if [[ -f "$HOME/.healthy" ]]; then s=running; else s=inactive; fi
      printf '[{"container":"anfs/postgres","status":"running"},{"container":"cnfs/gemstash","status":"%s","version":"0.1.0"}]\n' "$s" ;;
  exec) echo "Your new key is: s3cr3tk3y0123456789" ;;
esac
EOF
  stub curl <<'EOF'
echo "curl ${*: -1}" >> "$CALLS"
[[ "${*: -1}" == */health && -f "$HOME/.healthy" ]]
EOF
  stub bundle <<'EOF'
echo "bundle $* in $PWD" >> "$CALLS"
f="$HOME/.mirror"
case "$2" in
  get) [[ -f "$f" ]] || exit 1; echo "$4=$(cat "$f")" ;;
  set) echo "$5" > "$f" ;;
  unset) rm -f "$f" ;;
esac
EOF
  export CNFS_GEMS_TIMEOUT=2
}

@test "gems up starts cnfs/gemstash by its full name and waits for /health; once up, no pcm up" {
  gems_stubs
  run --separate-stderr "$CNFS" gems up
  [ "$status" -eq 0 ]
  grep -qx "pcm up cnfs/gemstash" "$CALLS"
  grep -qx "curl http://localhost:9292/health" "$CALLS"
  [[ "$stderr" == *"cnfs/gemstash is up: http://localhost:9292"* ]]
  [[ "$output" == *"next: cnfs gems mirror on"* ]]
  : > "$CALLS"
  run --separate-stderr "$CNFS" gems up
  [ "$status" -eq 0 ]
  ! grep -q "pcm up" "$CALLS"
  run --separate-stderr "$CNFS" gems status
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "service"$'\t'"running"$'\t'"cnfs/gemstash" ]
  [ "${lines[1]}" = "health"$'\t'"ok"$'\t'"http://localhost:9292/health" ]
  [ "${lines[2]}" = "mirror"$'\t'"off"$'\t'"rubygems.org direct" ]
  [ "${lines[3]}" = "key"$'\t'"missing"$'\t'"cnfs gems key (local)" ]
  run --separate-stderr "$CNFS" gems down
  [ "$status" -eq 0 ]
  grep -qx "pcm down cnfs/gemstash" "$CALLS"
  run --separate-stderr "$CNFS" gems status
  [ "${lines[0]}" = "service"$'\t'"inactive"$'\t'"cnfs/gemstash" ]
  [[ "${lines[1]}" == "health"$'\t'"failed"* ]]
}

@test "gems up fails when pcm does, or when /health never answers" {
  gems_stubs
  PCM_UP_FAILS=1 run --separate-stderr "$CNFS" gems up
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"pcm up cnfs/gemstash failed"* ]]
  stub pcm <<'EOF'
echo "pcm $*" >> "$CALLS"
EOF
  run --separate-stderr "$CNFS" gems up
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"/health did not answer within 2s"* ]]
}

@test "gems mirror on sets Bundler's global mirror (refused while down); off unsets it; down warns while set" {
  gems_stubs
  run --separate-stderr "$CNFS" gems mirror on
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cnfs gems up first"* ]]
  [ ! -f "$HOME/.mirror" ]
  "$CNFS" gems up 2>/dev/null
  run --separate-stderr "$CNFS" gems mirror on
  [ "$status" -eq 0 ]
  grep -qx "bundle config set --global mirror.https://rubygems.org http://localhost:9292 in $HOME" "$CALLS"
  run --separate-stderr "$CNFS" gems status
  [ "${lines[2]}" = "mirror"$'\t'"on"$'\t'"http://localhost:9292" ]
  run --separate-stderr "$CNFS" gems down
  [[ "$stderr" == *"Bundler's mirror is still http://localhost:9292"* ]]
  run --separate-stderr "$CNFS" gems mirror off
  [ "$status" -eq 0 ]
  [ ! -f "$HOME/.mirror" ]
  run "$CNFS" gems mirror maybe
  [ "$status" -eq 64 ]
  echo "http://elsewhere:9292" > "$HOME/.mirror"
  run --separate-stderr "$CNFS" gems status
  [ "${lines[2]}" = "mirror"$'\t'"warn"$'\t'"another: http://elsewhere:9292" ]
}

@test "gems key makes a push key in gemstash and stores it, local or fnox, never shown; kept unless -f" {
  gems_stubs
  run --separate-stderr "$CNFS" gems key
  [ "$status" -eq 0 ]
  grep -qx "pcm up cnfs/gemstash" "$CALLS"
  grep -qx "pcm exec cnfs/gemstash -- gemstash authorize push yank" "$CALLS"
  [[ "$output$stderr" != *s3cr3tk3y* ]]
  [[ "$stderr" == *"stored: ~/.gem/credentials (gemstash)"* ]]
  [ "$(ruby -ryaml -e 'puts YAML.safe_load_file(ARGV[0], permitted_classes: [Symbol])[:gemstash]' "$HOME/.gem/credentials")" = s3cr3tk3y0123456789 ]
  [ "$(stat -f %Lp "$HOME/.gem/credentials" 2>/dev/null || stat -c %a "$HOME/.gem/credentials")" = 600 ]
  run --separate-stderr "$CNFS" gems status
  [ "${lines[3]}" = "key"$'\t'"ok"$'\t'"~/.gem/credentials (gemstash)" ]
  # Stored: kept, no new key; -f makes one
  : > "$CALLS"
  run --separate-stderr "$CNFS" gems key
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"already stored"* ]]
  ! grep -q "pcm exec" "$CALLS"
  run --separate-stderr "$CNFS" gems key -f
  grep -q "pcm exec" "$CALLS"
  # fnox: the key piped to fnox set --global, never on its command line
  stub fnox <<'EOF'
echo "fnox $* stdin=$(cat)" >> "$CALLS"
mkdir -p "$XDG_CONFIG_HOME/fnox"; printf '[secrets]\n%s = 1\n' "${@: -1}" >> "$XDG_CONFIG_HOME/fnox/config.toml"
EOF
  : > "$CALLS"
  CNFS_SECRETS_STORE=fnox CNFS_FNOX_PROVIDER=op run --separate-stderr "$CNFS" gems key
  [ "$status" -eq 0 ]
  grep -qx "fnox set --global -p op CNFS_GEMSTASH_KEY stdin=s3cr3tk3y0123456789" "$CALLS"
  [[ "$output$stderr" != *s3cr3tk3y* ]]
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" gems status
  [ "${lines[3]}" = "key"$'\t'"ok"$'\t'"CNFS_GEMSTASH_KEY (fnox, global)" ]
  # No key printed by gemstash: failed, and nothing of its output shown
  stub pcm <<'EOF'
case "$1" in exec) echo "oops secret-ish"; exit 0 ;; esac
EOF
  run --separate-stderr "$CNFS" gems key -f
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"printed no key"* && "$stderr" != *oops* ]]
}

# A repo of two gems in lockstep (a root VERSION and CHANGELOG.md, each gem's version.rb and a
# lockfile pinning its sibling), committed; test, lint and audit as gems_repo and audit_repo stub
# them; gem builds <name>-<VERSION>.gem and records its pushes (ALREADY: one the server has,
# PUSH_FAILS: a failed push); gemstash as gems_stubs, a push key stored
release_repo() {
  audit_repo
  mv "$BATS_TEST_TMPDIR/bin/bundle" "$BATS_TEST_TMPDIR/bundle.tests"
  gems_stubs
  mv "$BATS_TEST_TMPDIR/bundle.tests" "$BATS_TEST_TMPDIR/bin/bundle"
  stub bundle-audit <<'EOF2'
echo "bundle-audit $* in ${PWD##*/}" >> "$CALLS"
o=""; while [[ $# -gt 0 ]]; do [[ "$1" != -o ]] || o="$2"; shift; done
[[ -z "$o" ]] || printf '{"results":[]}' > "$o"
EOF2
  local g
  echo 0.1.0 > "$HOME/repo/VERSION"
  printf '# Changelog\n\n## Unreleased\n\n- Things.\n' > "$HOME/repo/CHANGELOG.md"
  for g in one two; do
    rm -f "$HOME/repo/$g/x-$g.gemspec"
    printf 'Gem::Specification.new { |s| s.name = "x-%s" }\n' "$g" > "$HOME/repo/$g/x-$g.gemspec"
    printf 'module X\n  VERSION = "0.1.0"\nend\n' > "$HOME/repo/$g/lib/$g/version.rb"
    printf 'PATH\n  remote: .\n  specs:\n    x-%s (0.1.0)\n      x-one (= 0.1.0)\n\nGEM\n  specs:\n    rack (3.2.6)\n' "$g" > "$HOME/repo/$g/Gemfile.lock"
  done
  git -C "$HOME/repo" add -A
  git -C "$HOME/repo" -c user.email=t@t -c user.name=t commit -qm gems
  git -C "$HOME/repo" config user.email t@t
  git -C "$HOME/repo" config user.name t
  stub gem <<'EOF2'
case "$1" in
  build)
    v="$(cat ../VERSION)"; n="${2%.gemspec}"
    echo "gem build $2 at $v host=${CNFS_GEMS_PUSH_HOST:-} RUBYLIB=${RUBYLIB-unset} in ${PWD%/*}" >> "$CALLS"
    touch "$n-$v.gem" ;;
  push)
    echo "gem $* key=${GEM_HOST_API_KEY:-none}" >> "$CALLS"
    [[ -z "${PUSH_FAILS:-}" ]] || { echo "Internal server error"; exit 1; }
    [[ "${2##*/}" != "${ALREADY:-none}" ]] || { echo "Gem has already been pushed"; exit 1; }
    echo "Successfully registered gem" ;;
esac
EOF2
  mkdir -p "$HOME/.gem"
  printf -- '---\n:gemstash: k3y\n' > "$HOME/.gem/credentials"
  touch "$HOME/.healthy"
  cd "$HOME/repo"
}

@test "release --patch: test, lint and the audit, then VERSION, version.rb, lockfiles and CHANGELOG, a commit, built from it, pushed, tagged last" {
  release_repo
  run --separate-stderr "$CNFS" release --patch -m "Chorus-Item: x-1"
  [ "$status" -eq 0 ]
  # The checks, in the gems' dirs: tests, rubocop, brakeman and bundler-audit
  grep -qx "bundle exec rake test in one RUBYLIB=unset" "$CALLS"
  grep -qx "bundle exec rubocop in two RUBYLIB=unset" "$CALLS"
  grep -q "^brakeman .* $HOME/repo/one/test/dummy" "$CALLS"
  [ "$(cat VERSION)" = 0.1.1 ]
  grep -qx '  VERSION = "0.1.1"' one/lib/one/version.rb
  grep -qx '    x-two (0.1.1)' two/Gemfile.lock
  grep -qx '      x-one (= 0.1.1)' two/Gemfile.lock
  grep -qx '    rack (3.2.6)' two/Gemfile.lock
  [ "$(sed -n '3,7p' CHANGELOG.md)" = "## Unreleased"$'\n\n'"## 0.1.1 ($(date +%Y-%m-%d))"$'\n\n'"- Things." ]
  [ "$(git log -1 --format=%s)" = "release: v0.1.1" ]
  git log -1 --format=%B | grep -qx "Chorus-Item: x-1"
  [ -z "$(git status --porcelain)" ]
  [ "$(git rev-parse v0.1.1^{commit})" = "$(git rev-parse HEAD)" ]
  [ "$(git cat-file -t v0.1.1)" = tag ]
  # Built from the commit (a worktree, gone after), for the gem server; pushed with the key's name
  grep -q "^gem build x-one.gemspec at 0.1.1 host=http://localhost:9292/private RUBYLIB=unset in .*/cnfs-release\." "$CALLS"
  grep -qx "gem push $XDG_STATE_HOME/anfs/tools/cnfs/release/repo-0.1.1/x-one-0.1.1.gem --host http://localhost:9292/private --key gemstash key=none" "$CALLS"
  grep -q "gem push .*/x-two-0.1.1.gem" "$CALLS"
  [ "$(git worktree list | wc -l)" -eq 1 ]
  [[ "$stderr" == *"repo v0.1.1: 2 pushed, 0 already there, to http://localhost:9292/private; tagged v0.1.1"* ]]
  [[ "$output$stderr" != *k3y* ]]
  [[ "$stderr" == *"Total: 2 gems, 6 examples, 0 failures"* && "$stderr" != *"declares no --table"* ]]
  # Tagged: a second time is refused
  run --separate-stderr "$CNFS" release 0.1.1
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"v0.1.1 is already tagged"* ]]
}

@test "release --dry-run checks and builds HEAD, writes nothing; the audit is off, warn or block" {
  release_repo
  run --separate-stderr "$CNFS" release --minor --dry-run
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"would release 0.1.0 -> 0.2.0"* ]]
  grep -q "^gem build x-two.gemspec at 0.1.0 " "$CALLS"
  ! grep -q "gem push" "$CALLS"
  [ "$(cat VERSION)" = 0.1.0 ]
  [ -z "$(git status --porcelain)" ]
  [ -z "$(git tag)" ]
  # off: no audit; block: a finding stops it before anything is written; warn goes on
  : > "$CALLS"
  CNFS_RELEASE_AUDIT=off run --separate-stderr "$CNFS" release --minor -n
  [ "$status" -eq 0 ]
  ! grep -q "^brakeman" "$CALLS"
  FINDINGS=1 run --separate-stderr "$CNFS" release --minor --audit=block
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cnfs audit found something: no release (--audit=block)"* ]]
  [ "$(cat VERSION)" = 0.1.0 ]
  FINDINGS=1 run --separate-stderr "$CNFS" release --minor -n
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"the release goes on (warn"* ]]
  # A failed test stops it
  FAIL_GEM=two run --separate-stderr "$CNFS" release --minor
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cnfs test failed: no release"* ]]
  [ -z "$(git status --porcelain)" ]
}

@test "release refuses: no version, two, a bad one, one before VERSION, a bad --audit, uncommitted VERSION, no VERSION, version.rb off it" {
  release_repo
  run --separate-stderr "$CNFS" release
  [ "$status" -eq 64 ]
  [[ "$stderr" == *"which version: X.Y.Z, --patch, --minor or --major (VERSION is 0.1.0)"* ]]
  run --separate-stderr "$CNFS" release --patch --major
  [ "$status" -eq 64 ]
  run --separate-stderr "$CNFS" release 1.0
  [ "$status" -eq 64 ]
  run --separate-stderr "$CNFS" release 0.0.9
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"0.0.9 is before VERSION (0.1.0)"* ]]
  run --separate-stderr "$CNFS" release --patch --audit=maybe
  [ "$status" -eq 64 ]
  echo "- More." >> CHANGELOG.md
  run --separate-stderr "$CNFS" release --patch
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"uncommitted changes in what release commits: CHANGELOG.md"* ]]
  git checkout -q CHANGELOG.md
  printf 'module X\n  VERSION = "0.0.1"\nend\n' > one/lib/one/version.rb
  run --separate-stderr "$CNFS" release --patch
  [[ "$stderr" == *"one/lib/one/version.rb is not at VERSION (0.1.0)"* ]]
  git checkout -q one
  git rm -q VERSION
  run --separate-stderr "$CNFS" release --patch
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"has no VERSION"* ]]
  ! grep -q "bundle exec" "$CALLS"
}

@test "release 0.1.0: the current, untagged; a gem already there is skipped; a failed push leaves no tag and runs again; --to, no key" {
  release_repo
  PUSH_FAILS=1 run --separate-stderr "$CNFS" release 0.1.0
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gem push x-one-0.1.0.gem to http://localhost:9292/private failed"* ]]
  [ -z "$(git tag)" ]
  # The CHANGELOG is committed (VERSION as it is), and the release runs again from there
  [ "$(git log -1 --format=%s)" = "release: v0.1.0" ]
  [ "$(git diff HEAD~1 --name-only)" = CHANGELOG.md ]
  : > "$CALLS"
  ALREADY=x-one-0.1.0.gem run --separate-stderr "$CNFS" release 0.1.0
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"1 pushed, 1 already there"* ]]
  [ "$(grep -c '^## 0.1.0' CHANGELOG.md)" -eq 1 ]
  [ "$(git rev-parse v0.1.0^{commit})" = "$(git rev-parse HEAD)" ]
  # --to: that host, in allowed_push_host too; the local server is not started, no key passed
  rm -f "$HOME/.healthy" "$HOME/.gem/credentials"
  : > "$CALLS"
  run --separate-stderr "$CNFS" release --patch --to https://gems.example.com/private/
  [ "$status" -eq 0 ]
  grep -q "^gem build x-one.gemspec at 0.1.1 host=https://gems.example.com/private " "$CALLS"
  grep -q "^gem push .*/x-one-0.1.1.gem --host https://gems.example.com/private key=none$" "$CALLS"
  ! grep -q "^pcm up" "$CALLS"
  # The local server with no key stored: cnfs gems key first, before anything is written
  run --separate-stderr "$CNFS" release --patch
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"no push key in local: cnfs gems key first"* ]]
  [ "$(cat VERSION)" = 0.1.1 ]
}

# The package as installed in the cnfs source, so its events are cnfs's (events.sh's THE NAMESPACE)
installed_cnfs() {
  local src="$XDG_DATA_HOME/anfs/sources/cnfs/extensions/packages"
  mkdir -p "$src" "$HOME/.local/bin" "$XDG_STATE_HOME/anfs"
  cp -R "$BATS_TEST_DIRNAME/.." "$src/cli"
  ln -s "$src/cli/home/.local/bin/cnfs" "$HOME/.local/bin/cnfs"
  printf 'O\tcnfs\n' > "$XDG_STATE_HOME/anfs/sources.view"
  CNFS="$HOME/.local/bin/cnfs"
}

events() { cat "$XDG_STATE_HOME"/anfs/events/*/*.jsonl 2>/dev/null || true; }

@test "release logs one event, cnfs.release.made, when it is done; none for -n, a failure or a version already released" {
  release_repo
  installed_cnfs
  run --separate-stderr "$CNFS" release --patch -n
  [ "$status" -eq 0 ]
  FAIL_GEM=two run --separate-stderr "$CNFS" release --patch
  [ "$status" -eq 1 ]
  PUSH_FAILS=1 run --separate-stderr "$CNFS" release --patch
  [ "$status" -eq 1 ]
  [ -z "$(events)" ]
  run --separate-stderr "$CNFS" release 0.1.1 --to https://me:s3cret@gems.example.com/private
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"not recorded"* ]]
  run --separate-stderr "$CNFS" release 0.1.1
  [ "$status" -eq 1 ]
  [ "$(events | wc -l)" -eq 1 ]
  events | grep -qF '"type":"io.cnfs.release.made","subject":"repo/0.1.1"'
  # The release that failed pushing had moved VERSION: this one starts from it, no from
  [[ "$(events)" == *"\"data\":{\"repo\":\"repo\",\"version\":\"0.1.1\",\"tag\":\"v0.1.1\",\"commit\":\"$(git rev-parse --short HEAD)\",\"gems\":\"x-one,x-two\"}}" ]]
  [[ "$(events)" != *s3cret* && "$(events)" != *"$HOME"* && "$(events)" != *example.com* ]]
  run --separate-stderr "$CNFS" release --minor
  [ "$status" -eq 0 ]
  [ "$(events | wc -l)" -eq 2 ]
  events | grep -qF '"version":"0.2.0","from":"0.1.1","tag":"v0.2.0"'
}

# --- anfs rpc: how cnfs asks pcm (cnfs-2r0u) ----------------------------------------------------

@test "rpc: a write goes out under the write grant, streaming, each value a JSON string of its own" {
  SERVICES=authentik TENANTED=1 services_app
  CNFS_PORT=4000 run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS.rpc")" = 'write {"jsonrpc":"2.0","id":1,"method":"pcm.container.bind","params":{"container":"authentik","as":"cnfs/shop","setting":["slug=shop","redirect=http://localhost:4000/login-here/callback","redirect_regex=http://[a-z0-9-]+\\.localhost:4000/login-here/callback"],"streaming":true}}' ]
}

@test "rpc: gems status reads the list under the read grant, by the container's name" {
  gems_stubs
  run --separate-stderr "$CNFS" gems status
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS.rpc")" = 'read {"jsonrpc":"2.0","id":1,"method":"pcm.container.list","params":{"container":"cnfs/gemstash","columns":"status"}}' ]
}

@test "rpc: what pcm says as it works is shown, its result is not" {
  SERVICES=glitchtip services_app
  export RPC_ANSWER='{"jsonrpc":"2.0","method":"call.output","params":{"id":1,"data":{"note":"starting anfs/glitchtip"}}}
{"jsonrpc":"2.0","method":"call.output","params":{"id":1,"stream":"stderr","out":"a line of podman"}}
{"jsonrpc":"2.0","method":"call.output","params":{"id":1,"data":{"warning":"low memory"}}}
{"jsonrpc":"2.0","method":"call.output","params":{"id":1,"stream":"stdout","out":"{\"result\":{\"DSN\":\"http://sekrit@"}}
{"jsonrpc":"2.0","method":"call.output","params":{"id":1,"data":{"result":{"DSN":"http://sekrit@localhost:8000/3?a=b","URL":null}}}}
{"jsonrpc":"2.0","id":1,"result":{"exit":0}}
'
  run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [ "$output" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in config/partitia_telemetry.local.yml" ]
  [[ "$stderr" == *"pcm: starting anfs/glitchtip"* && "$stderr" == *"a line of podman"* ]]
  [[ "$stderr" == *"pcm: warning: low memory"* && "$stderr" == *"could not be read"* ]]
  [[ "$stderr" != *sekrit* ]]
  run ruby -ryaml -e 'puts YAML.load_file("config/partitia_telemetry.local.yml")["error_dsn"]'
  [ "$output" = "http://sekrit@localhost:8000/3?a=b" ]
  # -q: the warning, not the progress
  run --separate-stderr "$CNFS" -q services
  [[ "$stderr" == *"low memory"* && "$stderr" != *"starting anfs/glitchtip"* ]]
}

@test "rpc: the API's own error, no response or a needed terminal is said, and fails; pcm is not run instead" {
  SERVICES=glitchtip services_app
  RPC_ANSWER='{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"no method pcm.container.bind"}}' run --separate-stderr "$CNFS" services
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"anfs rpc pcm.container.bind: no method pcm.container.bind (-32601)"* ]]
  [ "$output" = "glitchtip"$'\t'"failed"$'\t'"pcm bind glitchtip exited 70" ]
  RPC_ANSWER= run --separate-stderr "$CNFS" services
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"anfs rpc pcm.container.bind: no response"* ]]
  RPC_ANSWER='{"jsonrpc":"2.0","id":1,"error":{"code":77,"message":"needs a terminal","data":{"exit":77,"needs":"terminal","command":["pcm","bind","glitchtip"]}}}' run --separate-stderr "$CNFS" services
  [[ "$stderr" == *"needs a terminal; run it there: pcm bind glitchtip"* ]]
  [ "$output" = "glitchtip"$'\t'"failed"$'\t'"pcm bind glitchtip exited 77" ]
  [ ! -s "$CALLS" ]
}

@test "rpc: a refusal is told from the response's fields; the call's limit is said as the API's" {
  smoke_app
  # Not streamed: what the tool said on stderr, its reason once, its next
  GT_FAIL=1 run --separate-stderr "$CNFS" smoke --timeout 0
  [ "$(grep -c 'bind: no web container' <<< "$stderr")" -eq 1 ]
  [[ "$stderr" == *"podman says"* && "$stderr" == *"next: pcm up glitchtip"* && "$stderr" != *"anfs rpc"* ]]
  RPC_ANSWER='{"jsonrpc":"2.0","id":1,"error":{"code":124,"message":"timed out after 300s","data":{"exit":124,"command":["pcm"]}}}' \
    run --separate-stderr "$CNFS" gems down
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"anfs rpc pcm.container.down: timed out after 300s"* ]]
  # Streamed: shown as it came, not again; a field error's line is the response's to tell
  SERVICES=glitchtip services_app
  stub pcm <<'EOF2'
printf 'pcm: looking\n{"error":"project is not a slug","field":"project","code":"invalid"}\nnext: pcm show glitchtip\n' >&2
exit 64
EOF2
  run --separate-stderr "$CNFS" services
  [ "$output" = "glitchtip"$'\t'"failed"$'\t'"pcm bind glitchtip exited 64" ]
  [ "$stderr" = "pcm: looking
next: pcm show glitchtip
pcm: project is not a slug (project: invalid)" ]
}

@test "rpc: ci sends the run's settings as params, streaming, and keeps progress out of its rows" {
  ci_repo
  cd "$HOME/repo"
  stub pcm <<'EOF2'
echo "ruby-ci: one" >&2
printf 'one\tpassed\t3 runs\t-\n'
EOF2
  run --separate-stderr "$CNFS" ci one
  [ "$status" -eq 0 ]
  [ "$output" = "one"$'\t'"passed"$'\t'"3 runs"$'\t'"-" ]
  [[ "$stderr" == *"ruby-ci: one"* ]]
  [ "$(cat "$CALLS.rpc")" = 'write {"jsonrpc":"2.0","id":1,"method":"pcm.container.run","params":{"container":"cnfs/ruby-ci","setting":["RUBY_CI_SRC='"$HOME"'/repo","RUBY_CI_TAG=4.0.7","RUBY_CI_BUNDLE_FROZEN=true"],"cmd":["ruby-ci","one"],"streaming":true}}' ]
}

# --- secrets: what fnox set and gem push say is masked --------------------------------------------

@test "a secret fnox set or gem push repeats is masked, on success and on failure" {
  services_app
  stub fnox <<'EOF'
case "$*" in
  get*) echo s3cr3tk3y0123456789 ;;
  *) v=$(cat); echo "stored $v"; echo "hint: fnox set $v" >&2; exit "${FNOX_RC:-0}" ;;
esac
EOF
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" services
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"stored <value>"* && "$stderr" == *"hint: fnox set <value>"* ]]
  [[ "$output$stderr" != *sekrit* ]]
  FNOX_RC=3 CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" services
  [ "$status" -eq 1 ]
  [ "${lines[2]}" = "glitchtip"$'\t'"failed"$'\t'"error_dsn not stored (fnox)" ]
  [[ "$output$stderr" != *sekrit* ]]
  gems_stubs
  FNOX_RC=3 CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" gems key
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"stored <CNFS_GEMSTASH_KEY>"* && "$stderr" == *"the push key was not stored (fnox)"* ]]
  [[ "$output$stderr" != *s3cr3tk3y* ]]
  release_repo
  stub gem <<'EOF'
case "$1" in
  build) n="${2%.gemspec}"; touch "$n-$(cat ../VERSION).gem" ;;
  push) echo "push with $GEM_HOST_API_KEY refused" >&2; exit 1 ;;
esac
EOF
  # the real tail: cnfs shows the last lines of a failed push
  rm "$BATS_TEST_TMPDIR/bin/tail"
  mkdir -p "$XDG_CONFIG_HOME/fnox"
  printf '[secrets]\nCNFS_GEMSTASH_KEY = 1\n' > "$XDG_CONFIG_HOME/fnox/config.toml"
  CNFS_SECRETS_STORE=fnox run --separate-stderr "$CNFS" release 0.1.0
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"push with <GEM_HOST_API_KEY> refused"* && "$stderr" == *"gem push x-one-0.1.0.gem"*"failed"* ]]
  [[ "$output$stderr" != *s3cr3tk3y* ]]
}

@test "package.yml declares every package whose tool cnfs calls: anfs/pcm, cnfs/rails" {
  run ruby -ryaml -e 'puts YAML.load_file(ARGV[0])["depends"].sort' "$BATS_TEST_DIRNAME/../package.yml"
  [ "$output" = "anfs/pcm"$'\n'"cnfs/rails" ]
}
