#!/usr/bin/env bats
# partitia — offline: a temp HOME, and `rails`, `tail` and an app's bin/dev are stubs that
# record how they were run.
#
#   bats packages/rails/tests/partitia.bats

bats_require_minimum_version 1.5.0
unset ANFS_WORK ANFS_WORK_SAID  # a person's ANFS_WORK never reaches a test (lib/anfs/work.sh)

setup() {
  PT="$BATS_TEST_DIRNAME/../home/.local/bin/partitia"
  SH="$BATS_TEST_DIRNAME/../home/.config/sh/partitia.sh"
  local lib="${ANFS_TEST_LIB:-$HOME/.local/lib/anfs}"
  [[ -f "$lib/bash.sh" && -f "$lib/table.sh" ]] || skip "anfs's libraries are not installed at $lib"
  mkdir -p "$BATS_TEST_TMPDIR/home/.local/lib" "$BATS_TEST_TMPDIR/bin"
  ln -s "$(cd "$lib" && pwd -P)" "$BATS_TEST_TMPDIR/home/.local/lib/anfs"
  # Canonical, so the paths partitia resolves compare equal (/var is a symlink on macOS)
  HOME=$(cd "$BATS_TEST_TMPDIR/home" && pwd -P)
  XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  XDG_STATE_HOME="$HOME/.local/state" XDG_CACHE_HOME="$HOME/.cache"
  unset PARTITIA_APPS_HOME PARTITIA_BIND PARTITIA_PORT PARTITIA_CD_FILE ANFS_DEBUG ANFS_JSON
  unset PARTITIA_SECRETS_STORE PARTITIA_FNOX_PROVIDER PARTITIA_SMOKE_TIMEOUT PARTITIA_LOGIN_USER PARTITIA_LOGIN_PASSWORD PCM_CONFIG_HOME PCM_CONTAINERS_HOME
  unset PARTITIA_CONFIG_HOME PARTITIA_DATA_HOME PARTITIA_STATE_HOME PARTITIA_CACHE_HOME
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  export ANFS_LOG=off ANFS_TABLE=tsv
  CALLS="$BATS_TEST_TMPDIR/calls"
  export CALLS
  stub rails <<'EOF'
echo "rails $*${PARTITIA_RECIPE:+ (recipe $PARTITIA_RECIPE)}" >> "$CALLS"
# rails new NAME / rails plugin new ... NAME: make what it would
if [[ "$1" == new ]]; then mkdir -p "$2/config" && touch "$2/config/application.rb"; fi
if [[ "$1" == plugin ]]; then mkdir -p "${@: -1}"; fi
EOF
  stub tail <<'EOF'
echo "tail $*" >> "$CALLS"
EOF
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  TEMPLATES="$XDG_CONFIG_HOME/rails"
  mkdir -p "$TEMPLATES/templates" "$HOME/apps"
  touch "$TEMPLATES/railsrc" "$TEMPLATES/main.rb" "$TEMPLATES/templates/"{dev,ui,_partial}.rb
  cd "$HOME"
}

stub() {
  { echo '#!/usr/bin/env bash'; cat; } > "$BATS_TEST_TMPDIR/bin/$1"
  chmod +x "$BATS_TEST_TMPDIR/bin/$1"
}

# An engine at $HOME/eng with a spec/dummy app
engine() {
  mkdir -p "$HOME/eng/lib/eng" "$HOME/eng/spec/dummy/config" "$HOME/eng/spec/dummy/app/models"
  touch "$HOME/eng/spec/dummy/config/application.rb"
}

@test "help lists the commands, and an unknown one is a usage error" {
  run "$PT" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"template <list|apply>"* ]]
  [[ "$output" == *"engine <new|check>"* ]]
  [[ "$output" == *"services"* ]]
  [[ "$output" == *"smoke"* ]]
  run "$PT" bogus
  [ "$status" -eq 64 ]
}

@test "template list leaves out partials; --json gives objects" {
  run "$PT" template ls
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "dev"$'\t'"~/.config/rails/templates/dev.rb" ]
  [ "${lines[1]}" = "ui"$'\t'"~/.config/rails/templates/ui.rb" ]
  [ "${#lines[@]}" -eq 2 ]
  run env -u ANFS_TABLE "$PT" template list --json
  [[ "$output" == '[{"template":"dev",'* ]]
}

@test "new runs rails new in PARTITIA_APPS_HOME with the options passed on" {
  export PARTITIA_APPS_HOME="$HOME/apps"
  run "$PT" new demo --css=tailwind
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new demo --css=tailwind" ]
  [ -f "$HOME/apps/demo/config/application.rb" ]
}

@test "new names the recipe beside the app" {
  echo "config: {}" > "$HOME/apps/single.yml"
  PARTITIA_APPS_HOME="$HOME/apps" run "$PT" new single
  [ "$status" -eq 0 ]
  [[ "$output" == *"Recipe: ~/apps/single.yml"* ]]
}

@test "new <recipe> <name> takes the recipe from PARTITIA_APPS_HOME, else the shipped ones" {
  export PARTITIA_APPS_HOME="$HOME/apps"
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/single.yml"
  echo "templates: {}" > "$TEMPLATES/recipes/multi.yml"
  run "$PT" new single demo --skip-kamal
  [ "$status" -eq 0 ]
  [[ "$output" == *"Recipe: ~/.config/rails/recipes/single.yml"* ]]
  [ "$(cat "$CALLS")" = "rails new demo --skip-kamal (recipe $TEMPLATES/recipes/single.yml)" ]
  # One in the apps dir wins over the shipped one
  echo "templates: {}" > "$HOME/apps/multi.yml"
  : > "$CALLS"
  run "$PT" new multi other
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new other (recipe $HOME/apps/multi.yml)" ]
}

@test "new: one word is the name, and an option after it is not a recipe" {
  export PARTITIA_APPS_HOME="$HOME/apps"
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/single.yml"
  run "$PT" new single
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new single" ]
  : > "$CALLS"
  run "$PT" new demo --database sqlite3
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails new demo --database sqlite3" ]
}

@test "new refuses a recipe that is not there, naming the ones that are" {
  export PARTITIA_APPS_HOME="$HOME/apps"
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/single.yml"
  echo "templates: {}" > "$HOME/apps/mine.yml"
  run "$PT" new nope demo
  [ "$status" -eq 64 ]
  [[ "$output" == *"no recipe nope (there are: mine single)"* ]]
  [ ! -e "$HOME/apps/demo" ]
  [ ! -s "$CALLS" ]
  run "$PT" new ../x demo
  [ "$status" -eq 64 ]
  run "$PT" __complete new ""
  [[ "$output" == *mine* && "$output" == *single* ]]
}

@test "new <recipe> passes the recipe to <name>.sh too" {
  mkdir -p "$TEMPLATES/recipes"
  echo "templates: {}" > "$TEMPLATES/recipes/multi.yml"
  cat > "$HOME/apps/dust.sh" <<'EOF'
echo "script $PARTITIA_APP $PARTITIA_RECIPE" >> "$CALLS"
mkdir -p "$PARTITIA_APP"
EOF
  PARTITIA_APPS_HOME="$HOME/apps" run "$PT" new multi dust
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "script dust $TEMPLATES/recipes/multi.yml" ]
}

@test "new refuses an app that is there, and -f replaces it" {
  export PARTITIA_APPS_HOME="$HOME/apps"
  mkdir -p "$HOME/apps/demo"
  touch "$HOME/apps/demo/keep"
  run "$PT" new demo
  [ "$status" -eq 1 ]
  [[ "$output" == *"-f replaces it"* ]]
  [ -f "$HOME/apps/demo/keep" ]
  run "$PT" new demo -f
  [ "$status" -eq 0 ]
  [ ! -f "$HOME/apps/demo/keep" ]
}

@test "apps live in ~/.local/share/partitia/apps unless set, never the current dir" {
  mkdir -p "$HOME/pkg"
  touch "$HOME/pkg/package.yml" "$HOME/pkg/install.sh"
  cd "$HOME/pkg"
  run "$PT" ls
  [ "$status" -eq 0 ]
  [[ "$output" == *"no apps or recipes in ~/.local/share/partitia/apps"* ]]
  run "$PT" new demo
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/partitia/apps/demo/config/application.rb" ]
  [ ! -e "$HOME/pkg/demo" ]
  PARTITIA_APPS_HOME="$HOME/typo" run "$PT" ls
  [ "$status" -eq 1 ]
  [[ "$output" == *"PARTITIA_APPS_HOME is not a directory: ~/typo"* ]]
  [ ! -e "$HOME/typo" ]
}

@test "new runs <name>.sh instead of rails new, with PARTITIA_APP set" {
  cat > "$HOME/apps/dust.sh" <<'EOF'
echo "script $PARTITIA_APP $*" >> "$CALLS"
mkdir -p "$PARTITIA_APP"
EOF
  PARTITIA_APPS_HOME="$HOME/apps" run "$PT" new dust --flag
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "script dust --flag" ]
}

@test "new refuses a name that is not one, and fails when nothing was made" {
  run "$PT" new ../escape
  [ "$status" -eq 64 ]
  stub rails <<'EOF'
exit 0
EOF
  run "$PT" new ghost
  [ "$status" -eq 1 ]
  [[ "$output" == *"no app at ~/.local/share/partitia/apps/ghost afterwards"* ]]
}

@test "engine new is mountable with a spec/dummy; --full and --plain narrow it" {
  run "$PT" engine new one
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails plugin new -T --rc $XDG_CONFIG_HOME/rails/railsrc --full --dummy-path=spec/dummy --mountable one" ]
  : > "$CALLS"
  run "$PT" engine new two --full
  [ "$(cat "$CALLS")" = "rails plugin new -T --rc $XDG_CONFIG_HOME/rails/railsrc --full --dummy-path=spec/dummy two" ]
  : > "$CALLS"
  run "$PT" engine new three --plain --skip-git
  [ "$(cat "$CALLS")" = "rails plugin new -T --rc $XDG_CONFIG_HOME/rails/railsrc --skip-git three" ]
  run "$PT" engine new four --plain --full
  [ "$status" -eq 64 ]
}

@test "the shell function cds into what new and engine new made, and not on failure" {
  PARTITIA_APPS_HOME="$HOME/apps" run bash -c "PATH='$(dirname "$PT"):$PATH'; source '$SH'; partitia new demo >/dev/null && pwd"
  [ "$status" -eq 0 ]
  [ "${lines[-1]}" = "$HOME/apps/demo" ]
  run bash -c "PATH='$(dirname "$PT"):$PATH'; source '$SH'; partitia engine new eng >/dev/null && pwd"
  [ "${lines[-1]}" = "$HOME/eng" ]
  PARTITIA_APPS_HOME="$HOME/apps" run bash -c "PATH='$(dirname "$PT"):$PATH'; source '$SH'; partitia new demo >/dev/null 2>&1; pwd"
  [ "${lines[-1]}" = "$HOME" ]
}

@test "path toggles between an engine and its dummy, from anywhere in either" {
  engine
  cd "$HOME/eng/lib/eng"
  run "$PT" path
  [ "$output" = "$HOME/eng/spec/dummy" ]
  cd "$HOME/eng/spec/dummy/app/models"
  run "$PT" path
  [ "$output" = "$HOME/eng" ]
  cd "$HOME"
  run "$PT" path
  [ "$status" -eq 1 ]
}

@test "path <app> is an app in PARTITIA_APPS_HOME, and completes from there" {
  mkdir -p "$HOME/apps/demo/config" "$HOME/apps/notes"
  touch "$HOME/apps/demo/config/application.rb"
  export PARTITIA_APPS_HOME="$HOME/apps"
  run "$PT" path demo
  [ "$output" = "$HOME/apps/demo" ]
  run "$PT" path notes
  [ "$status" -eq 1 ]
  run "$PT" __complete path ""
  [[ "$output" == *demo* ]]
  [[ "$output" != *notes* ]]
}

@test "list shows apps and recipes not made yet; --json gives objects" {
  mkdir -p "$HOME/apps/demo/config" "$HOME/apps/single/config" "$HOME/apps/notes"
  touch "$HOME/apps/demo/config/application.rb" "$HOME/apps/single/config/application.rb"
  echo "config: {}" > "$HOME/apps/single.yml"
  echo "config: {}" > "$HOME/apps/multi.yml"
  touch "$HOME/apps/dust.sh"
  export PARTITIA_APPS_HOME="$HOME/apps"
  run "$PT" ls
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "demo"$'\t'"created"$'\t'"-"$'\t'"~/apps/demo" ]
  [ "${lines[1]}" = "dust"$'\t'"not created"$'\t'"~/apps/dust.sh"$'\t'"-" ]
  [ "${lines[2]}" = "multi"$'\t'"not created"$'\t'"~/apps/multi.yml"$'\t'"-" ]
  [ "${lines[3]}" = "single"$'\t'"created"$'\t'"~/apps/single.yml"$'\t'"~/apps/single" ]
  [ "${#lines[@]}" -eq 4 ]
  run env -u ANFS_TABLE "$PT" list --json
  [[ "$output" == '[{"app":"demo","status":"created","recipe":null,'* ]]
  PARTITIA_APPS_HOME="$HOME/apps/notes" run "$PT" list
  [[ "$output" == *"no apps or recipes in ~/apps/notes"* ]]
}

@test "list shows the recipe an app recorded in its partitia.yml" {
  mkdir -p "$TEMPLATES/recipes" "$HOME/apps/one/config" "$HOME/apps/two/config" "$HOME/apps/three/config"
  echo "templates: {}" > "$TEMPLATES/recipes/multi.yml"
  touch "$HOME/apps/one/config/application.rb" "$HOME/apps/two/config/application.rb" "$HOME/apps/three/config/application.rb"
  printf '# made by pt new\nrecipe: multi\ntemplates: {}\n' > "$HOME/apps/one/partitia.yml"
  printf 'recipe: gone\n' > "$HOME/apps/two/partitia.yml"
  echo "config: {}" > "$HOME/apps/three.yml"
  PARTITIA_APPS_HOME="$HOME/apps" run "$PT" ls
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "one"$'\t'"created"$'\t'"~/.config/rails/recipes/multi.yml"$'\t'"~/apps/one" ]
  [ "${lines[1]}" = "three"$'\t'"created"$'\t'"~/apps/three.yml"$'\t'"~/apps/three" ]
  [ "${lines[2]}" = "two"$'\t'"created"$'\t'"gone"$'\t'"~/apps/two" ]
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

@test "the single and multi recipes select the engines in D3's order, and answer every question" {
  RAILS_SRC="$BATS_TEST_DIRNAME/../home/.config/rails"
  ruby -e 'require "active_support"' 2>/dev/null || skip "no ruby with activesupport"
  mkdir -p "$HOME/apps/app"
  cp "$RAILS_SRC/partitia.yml" "$TEMPLATES/partitia.yml"
  PARTITIA_RECIPE="$RAILS_SRC/recipes/single.yml" run recipe_config
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "strict=true templates=dev,partitia" ]
  [ "${lines[1]}" = "engines=support,dev,telemetry,iam,cognito" ]
  [ "${lines[2]}" = "tenants=" ]
  [ "${lines[3]}" = "dev asks=" ]
  PARTITIA_RECIPE="$RAILS_SRC/recipes/multi.yml" run recipe_config
  [ "${lines[0]}" = "strict=true templates=dev,partitia" ]
  [ "${lines[1]}" = "engines=tenanted,support,dev,telemetry,iam,cognito" ]
  [ "${lines[2]}" = "tenants=acme" ]
  [ "${lines[3]}" = "dev asks=" ]
  # The recipe wins over the app's recorded partitia.yml; <name>.yml beside the app over both
  printf 'recipe: x\ntemplates:\n  partitia:\n    engines: [support]\n' > "$HOME/apps/app/partitia.yml"
  PARTITIA_RECIPE="$RAILS_SRC/recipes/multi.yml" run recipe_config
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "engines=tenanted,support,dev,telemetry,iam,cognito" ]
  PARTITIA_RECIPE="" run recipe_config
  [ "${lines[1]}" = "engines=support" ]
  printf 'templates:\n  partitia:\n    engines: [iam]\n' > "$HOME/apps/app.yml"
  PARTITIA_RECIPE="$RAILS_SRC/recipes/multi.yml" run recipe_config
  [ "${lines[1]}" = "engines=iam" ]
  # No recipe at all: no partitia template, as before
  rm "$HOME/apps/app.yml" "$HOME/apps/app/partitia.yml"
  PARTITIA_RECIPE="" run recipe_config
  [ "${lines[0]}" = "strict=true templates=dev,ui" ]
}

@test "server runs bin/dev with BINDING and PORT, from an engine's dummy" {
  engine
  mkdir -p "$HOME/eng/spec/dummy/bin"
  cat > "$HOME/eng/spec/dummy/bin/dev" <<'EOF'
#!/usr/bin/env bash
echo "bin/dev $PWD $BINDING $PORT" >> "$CALLS"
EOF
  chmod +x "$HOME/eng/spec/dummy/bin/dev"
  cd "$HOME/eng"
  run "$PT" server 4123
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "bin/dev $HOME/eng/spec/dummy 0.0.0.0 4123" ]
  : > "$CALLS"
  PARTITIA_BIND=127.0.0.1 run "$PT" s 4124
  [ "$(cat "$CALLS")" = "bin/dev $HOME/eng/spec/dummy 127.0.0.1 4124" ]
}

@test "server without bin/dev runs rails server; outside an app it fails" {
  mkdir -p "$HOME/app/config"
  touch "$HOME/app/config/application.rb"
  cd "$HOME/app"
  run "$PT" server 4125
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails server -b 0.0.0.0 -p 4125" ]
  cd "$HOME"
  run "$PT" server 4125
  [ "$status" -eq 1 ]
  [[ "$output" == *"not in a Rails app or engine"* ]]
  cd "$HOME/app"
  run "$PT" server port
  [ "$status" -eq 64 ]
}

@test "log follows the environment's log, by prefix" {
  engine
  cd "$HOME/eng"
  run "$PT" log
  [ "$(cat "$CALLS")" = "tail -F $HOME/eng/spec/dummy/log/development.log" ]
  [ -f "$HOME/eng/spec/dummy/log/development.log" ]
  : > "$CALLS"
  run "$PT" log t
  [ "$(cat "$CALLS")" = "tail -F $HOME/eng/spec/dummy/log/test.log" ]
  run "$PT" log staging
  [ "$status" -eq 64 ]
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

@test "ci runs the workflow's Ruby and gem matrix through pcm run ruby-ci" {
  ci_repo
  cd "$HOME/repo/one"
  PCM_ROWS='one\tpassed\t3 examples, 0 failures\tno offenses\ntwo\tpassed\t-\tno offenses\n' run --separate-stderr "$PT" ci
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "pcm run ruby-ci -- ruby-ci one two src=$HOME/repo tag=4.0.7" ]
  [ "${lines[0]}" = "one"$'\t'"passed"$'\t'"3 examples, 0 failures"$'\t'"no offenses" ]
  [ "${lines[1]}" = "two"$'\t'"passed"$'\t'"-"$'\t'"no offenses" ]
  [[ "$stderr" == *"Ruby 4.0.7: one two"* ]]
  [ "${#lines[@]}" -eq 2 ]
  run --separate-stderr env -u ANFS_TABLE PCM_ROWS='one\tpassed\t-\tno offenses\n' "$PT" ci one --json
  [ "$output" = '[{"gem":"one","status":"passed","specs":null,"lint":"no offenses"}]' ]
}

@test "ci takes gems from the matrix, and refuses one that is not in it" {
  ci_repo
  cd "$HOME/repo"
  PCM_ROWS='two\tpassed\t-\tno offenses\n' run "$PT" ci two
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "pcm run ruby-ci -- ruby-ci two src=$HOME/repo tag=4.0.7" ]
  run "$PT" ci three
  [ "$status" -eq 64 ]
  [[ "$output" == *"three is not in the CI matrix (one two)"* ]]
}

@test "ci shows the rows and exits 1 when a gem failed; fails plainly when nothing ran" {
  ci_repo
  cd "$HOME/repo"
  PCM_ROWS='one\tfailed\t3 examples, 1 failure\tno offenses\n' PCM_RC=1 run --separate-stderr "$PT" ci one
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "one"$'\t'"failed"$'\t'"3 examples, 1 failure"$'\t'"no offenses" ]
  PCM_RC=126 run "$PT" ci one
  [ "$status" -eq 1 ]
  [[ "$output" == *"pcm run ruby-ci failed (exit 126) before testing anything"* ]]
}

@test "ci warns that uncommitted work is not tested; needs a repo with a workflow" {
  ci_repo
  touch "$HOME/repo/one/new.rb"
  cd "$HOME/repo"
  PCM_ROWS='one\tpassed\t-\t-\n' run "$PT" ci one
  [[ "$output" == *"uncommitted changes are not tested"* ]]
  rm "$HOME/repo/.github/workflows/ci.yml"
  run "$PT" ci
  [ "$status" -eq 1 ]
  [[ "$output" == *"no .github/workflows/ci.yml"* ]]
  cd "$HOME"
  run "$PT" ci
  [[ "$output" == *"not in a git repo"* ]]
}

# A repo with two engines: good meets every check; bad breaks several
check_repo() {
  local g
  mkdir -p "$HOME/eng/.github/workflows"
  printf 'jobs:\n  test:\n    strategy:\n      matrix:\n        gem: [ good ]\n' > "$HOME/eng/.github/workflows/ci.yml"
  for g in good bad; do
    mkdir -p "$HOME/eng/$g/lib/partitia/$g" "$HOME/eng/$g/spec/dummy/config" "$HOME/eng/$g/app/views/things"
    touch "$HOME/eng/$g/spec/dummy/config/database.yml"
  done
  cat > "$HOME/eng/good/partitia-good.gemspec" <<'EOF'
  spec.name = "partitia-good"
  spec.required_ruby_version = ">= 3.2"
EOF
  printf 'PLATFORMS\n  aarch64-linux-gnu\n  arm64-darwin\n  x86_64-linux-gnu\n\n' > "$HOME/eng/good/Gemfile.lock"
  echo "ActiveRecord::Migration.maintain_test_schema!" > "$HOME/eng/good/spec/rails_helper.rb"
  printf 'class Engine < ::Rails::Engine\n  Partitia::Support.plugins << self\nend\n' > "$HOME/eng/good/lib/partitia/good/engine.rb"
  mkdir -p "$HOME/eng/good/lib/generators/partitia/good/install"
  printf '%s\n' 'insert_into_file "f", "x", after: /y/, force: true' \
    'template "database.yml", "config/database.yml", force: true # §5: stock file only' \
    > "$HOME/eng/good/lib/generators/partitia/good/install/install_generator.rb"
  touch "$HOME/eng/good/app/views/things/index.rb"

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
  run "$PT" engine check good
  [ "$status" -eq 0 ]
  [[ "$output" == *"Every check passes (1 gems)"* ]]
  run "$PT" engine check good --all
  [[ "$output" == *"good"$'\t'"ok"$'\t'"§3 registers"* ]]
}

@test "engine check lists what fails and warns, and exits 1" {
  check_repo
  cd "$HOME/eng"
  run "$PT" engine check bad
  [ "$status" -eq 1 ]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§10 required_ruby_version"* ]]
  [[ "$output" == *"§10 lockfile platform"$'\t'"x86_64-linux-gnu missing"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§10 CI matrix"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§10 test schema"* ]]
  [[ "$output" == *"§5 no overwrite"$'\t'"a generator overwrites with force: true: lib/generators/partitia/bad/views/views_generator.rb"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§3 registers"* ]]
  [[ "$output" == *"bad"$'\t'"fail"$'\t'"§5 install generator"* ]]
  [[ "$output" == *"bad"$'\t'"warn"$'\t'"§8 views"* ]]
  [[ "$output" != *$'\t'"ok"$'\t'* ]]
  run "$PT" engine check
  [ "$status" -eq 1 ]
  [[ "$output" != *"good"* ]]
  run "$PT" engine check nope
  [ "$status" -eq 64 ]
}

@test "template apply runs app:template in the app with the template's path" {
  engine
  cd "$HOME/eng"
  run "$PT" template apply dev
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "rails app:template LOCATION=$XDG_CONFIG_HOME/rails/templates/dev.rb" ]
  : > "$CALLS"
  run "$PT" template apply main
  [ "$(cat "$CALLS")" = "rails app:template LOCATION=$XDG_CONFIG_HOME/rails/main.rb" ]
  run "$PT" template apply nope
  [ "$status" -eq 1 ]
}

# An app at $HOME/shop whose bin/rails answers the services probe with $PROBE (default: cognito
# and telemetry, cognito's config agreeing with pcm), and a pcm that records how it was run and
# prints what the hooks print. The DSN's key is "sekrit": it must never be shown.
services_app() {
  local tgem="$HOME/gems/telemetry"
  mkdir -p "$HOME/shop/config" "$HOME/shop/bin" "$tgem"
  touch "$HOME/shop/config/application.rb"
  printf 'Rails.application.routes.draw do\n  mount Partitia::Cognito::Engine => "/login-here"\nend\n' > "$HOME/shop/config/routes.rb"
  printf '/log/*' > "$HOME/shop/.gitignore"
  : "${PROBE:=pt:engine\tpartitia-cognito\tauthentik\t$HOME/gems/cognito\npt:engine\tpartitia-telemetry\ttelemetry glitchtip\t$tgem\npt:slug\tshop\npt:cognito\thttp://localhost:9000/application/o/shop/\tshop\n}"
  export PROBE
  cat > "$HOME/shop/bin/rails" <<'EOF'
#!/usr/bin/env bash
echo "bin/rails $1 $2 $3" >> "$CALLS"
echo "boot noise"
printf '%b' "$PROBE"
EOF
  chmod +x "$HOME/shop/bin/rails"
  stub pcm <<'EOF'
echo "pcm $*" >> "$CALLS"
[[ " $* " == *" ${PCM_FAIL:-none} "* ]] && exit 1
case "$1 $2" in
  "provision authentik") printf 'ISSUER=http://localhost:9000/application/o/shop/\nCLIENT_ID=shop\nCLIENT_TYPE=public\n' ;;
  "provision glitchtip") printf 'DSN=http://sekrit@localhost:8000/3\nINTERNAL_DSN=http://sekrit@glitchtip_web_1:8000/3\nORG=partitia\nPROJECT=shop\nURL=http://localhost:8000/partitia/issues?project=3\n' ;;
esac
exit 0
EOF
  # Dashboards come from the telemetry gem's checkout
  git -C "$tgem" init -q
  cd "$HOME/shop"
}

@test "services provisions each declared service through pcm, for the app" {
  services_app
  PARTITIA_PORT=4000 run --separate-stderr "$PT" services
  [ "$status" -eq 0 ]
  grep -qx "bin/rails runner -e development" "$CALLS"
  grep -qx "pcm provision authentik --as partitia/shop slug=shop redirect=http://localhost:4000/login-here/callback" "$CALLS"
  grep -qx "pcm provision glitchtip --as partitia/shop org=partitia project=shop" "$CALLS"
  [ "${lines[0]}" = "authentik"$'\t'"provisioned"$'\t'"http://localhost:9000/application/o/shop/" ]
  [[ "${lines[1]}" == "telemetry"$'\t'"configured"$'\t'"GRAFANA_DASHBOARDS_DIR=$HOME/gems/telemetry/dashboards"* ]]
  [ "${lines[2]}" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in config/partitia_telemetry.local.yml" ]
  [ "${#lines[@]}" -eq 3 ]
  [[ "$output$stderr" != *sekrit* ]]
  run env -u ANFS_TABLE "$PT" services --json
  [[ "$output" == '[{"service":"authentik","status":"provisioned",'* ]]
  [[ "$output" != *sekrit* ]]
}

@test "services also registers every tenant subdomain's callback, as a regex, when the app has tenanted" {
  PROBE='pt:engine\tpartitia-cognito\tauthentik\t/x\npt:slug\tshop\npt:cognito\thttp://localhost:9000/application/o/shop/\tshop\npt:tenanted\n'
  services_app
  PARTITIA_PORT=4000 run --separate-stderr "$PT" services
  [ "$status" -eq 0 ]
  grep -qxF 'pcm provision authentik --as partitia/shop slug=shop redirect=http://localhost:4000/login-here/callback redirect_regex=http://[a-z0-9-]+\.localhost:4000/login-here/callback' "$CALLS"
  PARTITIA_PORT=4000 run --separate-stderr "$PT" services --down
  grep -qxF 'pcm deprovision authentik --as partitia/shop slug=shop redirect=http://localhost:4000/login-here/callback redirect_regex=http://[a-z0-9-]+\.localhost:4000/login-here/callback' "$CALLS"
}

@test "services puts the DSN in a gitignored local yml, merging, once" {
  services_app
  printf 'service_name: shop\n' > config/partitia_telemetry.local.yml
  run "$PT" services
  [ "$status" -eq 0 ]
  run ruby -ryaml -e 'p YAML.load_file("config/partitia_telemetry.local.yml")'
  [ "$output" = '{"service_name" => "shop", "error_dsn" => "http://sekrit@localhost:8000/3"}' ]
  [ "$(stat -c %a config/partitia_telemetry.local.yml 2>/dev/null || stat -f %Lp config/partitia_telemetry.local.yml)" = 600 ]
  [ "$(grep -cxF '/config/*.local.yml' .gitignore)" -eq 1 ]
  [ "$(head -n 1 .gitignore)" = "/log/*" ]
  run "$PT" services
  [ "$(grep -cxF '/config/*.local.yml' .gitignore)" -eq 1 ]
}

@test "services points pcm's telemetry at the gem's dashboards once, keeping a value set" {
  services_app
  local env="$XDG_CONFIG_HOME/pcm/containers/telemetry/local.env"
  run "$PT" services
  [ -f "$HOME/gems/telemetry/dashboards/.keep" ]
  [ "$(cat "$env")" = "GRAFANA_DASHBOARDS_DIR=$HOME/gems/telemetry/dashboards" ]
  run "$PT" services
  [ "$(wc -l < "$env" | tr -d ' ')" = 1 ]
  echo "GRAFANA_DASHBOARDS_DIR=/mine" > "$env"
  run "$PT" services
  [[ "$output" == *"telemetry"$'\t'"configured"$'\t'"GRAFANA_DASHBOARDS_DIR=/mine"* ]]
  [ "$(cat "$env")" = "GRAFANA_DASHBOARDS_DIR=/mine" ]
  PCM_CONTAINERS_HOME="$HOME/pcmc" run "$PT" services
  [ -f "$HOME/pcmc/telemetry/local.env" ]
}

@test "services reports a cognito config that disagrees with pcm, and exits 1" {
  PROBE='pt:engine\tpartitia-cognito\tauthentik\t/x\npt:slug\tshop\npt:cognito\thttp://idp.example/\tshop\n'
  services_app
  run --separate-stderr "$PT" services
  [ "$status" -eq 1 ]
  [ "$output" = "authentik"$'\t'"mismatch"$'\t'"development config: issuer http://idp.example/, pcm's http://localhost:9000/application/o/shop/" ]
}

@test "services: an unknown service is unsupported; no services, nothing to do" {
  PROBE='pt:engine\tpartitia-mail\tmailpit\t/x\npt:slug\tshop\n'
  services_app
  run --separate-stderr "$PT" services
  [ "$status" -eq 0 ]
  [ "$output" = "mailpit"$'\t'"unsupported"$'\t'"partitia-mail declares it; pt services does not know it" ]
  ! grep -q '^pcm provision' "$CALLS"
  PROBE='pt:slug\tshop\n' run --separate-stderr "$PT" services
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"No engine in ~/shop declares a service"* ]]
}

@test "services --down deprovisions with the same settings and stores nothing" {
  services_app
  run --separate-stderr "$PT" services --down
  [ "$status" -eq 0 ]
  grep -qx "pcm deprovision authentik --as partitia/shop slug=shop redirect=http://localhost:3000/login-here/callback" "$CALLS"
  grep -qx "pcm deprovision glitchtip --as partitia/shop org=partitia project=shop" "$CALLS"
  [ "${lines[0]}" = "authentik"$'\t'"deprovisioned"$'\t'"slug shop" ]
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop" ]
  [ "${#lines[@]}" -eq 2 ]
  [ ! -e config/partitia_telemetry.local.yml ]
  [ ! -e "$XDG_CONFIG_HOME/pcm/containers/telemetry/local.env" ]
  PCM_FAIL=glitchtip run --separate-stderr "$PT" services --down
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "glitchtip"$'\t'"failed"$'\t'"pcm deprovision glitchtip exited 1" ]
}

@test "services fails a row when pcm fails, and refuses an unknown secrets store" {
  services_app
  PCM_FAIL=authentik run --separate-stderr "$PT" services
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "authentik"$'\t'"failed"$'\t'"pcm provision authentik exited 1" ]
  [ "${lines[2]}" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in config/partitia_telemetry.local.yml" ]
  : > "$CALLS"
  PARTITIA_SECRETS_STORE=vault run "$PT" services
  [ "$status" -eq 1 ]
  [[ "$output" == *"PARTITIA_SECRETS_STORE is local or fnox, not 'vault'"* ]]
  [ ! -s "$CALLS" ]
}

@test "services with the fnox store pipes the DSN to fnox set in the app's fnox.toml" {
  services_app
  stub fnox <<'EOF'
echo "fnox $* in $PWD stdin=$(cat)" >> "$CALLS.fnox"
echo "fnox $*" >> "$CALLS"
EOF
  PARTITIA_SECRETS_STORE=fnox run --separate-stderr "$PT" services
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "glitchtip"$'\t'"provisioned"$'\t'"error_dsn in PARTITIA_TELEMETRY_ERROR_DSN (fnox.toml)" ]
  grep -qx "fnox -c fnox.toml set PARTITIA_TELEMETRY_ERROR_DSN" "$CALLS"
  [ "$(cat "$CALLS.fnox")" = "fnox -c fnox.toml set PARTITIA_TELEMETRY_ERROR_DSN in $HOME/shop stdin=http://sekrit@localhost:8000/3" ]
  [ -f fnox.toml ]
  [ ! -e config/partitia_telemetry.local.yml ]
  [[ "$output$stderr" != *sekrit* ]]
  PARTITIA_SECRETS_STORE=fnox PARTITIA_FNOX_PROVIDER=op run "$PT" services
  grep -qx "fnox -c fnox.toml set -p op PARTITIA_TELEMETRY_ERROR_DSN" "$CALLS"
}

@test "services <app> is an app in PARTITIA_APPS_HOME" {
  services_app
  mkdir -p "$HOME/apps"
  mv "$HOME/shop" "$HOME/apps/shop"
  cd "$HOME"
  PARTITIA_APPS_HOME="$HOME/apps" run --separate-stderr "$PT" services shop
  [ "$status" -eq 0 ]
  [ -f "$HOME/apps/shop/config/partitia_telemetry.local.yml" ]
  PARTITIA_APPS_HOME="$HOME/apps" run "$PT" services nope
  [ "$status" -eq 1 ]
  run "$PT" services
  [[ "$output" == *"not in a Rails app or engine"* ]]
}

@test "server runs under fnox exec when the app has a fnox.toml" {
  mkdir -p "$HOME/app/config"
  touch "$HOME/app/config/application.rb" "$HOME/app/fnox.toml"
  stub fnox <<'EOF'
echo "fnox $*" >> "$CALLS"
EOF
  cd "$HOME/app"
  run "$PT" server 4126
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "fnox exec -- rails server -b 0.0.0.0 -p 4126" ]
}

@test "services --down takes the DSN out of the local store, and the file once it is empty" {
  services_app
  run "$PT" services
  [ -f config/partitia_telemetry.local.yml ]
  run --separate-stderr "$PT" services --down
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop; error_dsn removed from config/partitia_telemetry.local.yml" ]
  [ ! -e config/partitia_telemetry.local.yml ]
  printf 'service_name: shop\nerror_dsn: http://sekrit@localhost:8000/3\n' > config/partitia_telemetry.local.yml
  run --separate-stderr "$PT" services --down
  run ruby -ryaml -e 'p YAML.load_file("config/partitia_telemetry.local.yml")'
  [ "$output" = '{"service_name" => "shop"}' ]
  # Nothing there: nothing to say, and still deprovisioned
  run --separate-stderr "$PT" services --down
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop" ]
  [[ "$output$stderr" != *sekrit* ]]
}

@test "services --down with the fnox store runs fnox remove in the app's fnox.toml, only when it is there" {
  services_app
  stub fnox <<'EOF2'
echo "fnox $* in $PWD" >> "$CALLS"
EOF2
  PARTITIA_SECRETS_STORE=fnox run --separate-stderr "$PT" services --down
  [ "$status" -eq 0 ]
  ! grep -q '^fnox' "$CALLS"
  printf '[secrets]\nPARTITIA_TELEMETRY_ERROR_DSN = { provider = "op", value = "x" }\n' > fnox.toml
  PARTITIA_SECRETS_STORE=fnox run --separate-stderr "$PT" services --down
  [ "$status" -eq 0 ]
  grep -qx "fnox -c fnox.toml remove PARTITIA_TELEMETRY_ERROR_DSN in $HOME/shop" "$CALLS"
  [ "${lines[1]}" = "glitchtip"$'\t'"deprovisioned"$'\t'"project partitia/shop; error_dsn removed from PARTITIA_TELEMETRY_ERROR_DSN (fnox.toml)" ]
  stub fnox <<'EOF2'
exit 1
EOF2
  PARTITIA_SECRETS_STORE=fnox run --separate-stderr "$PT" services --down
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "glitchtip"$'\t'"failed"$'\t'"project partitia/shop gone; error_dsn not removed (fnox)" ]
}

# An app at $HOME/shop served at localhost:3000 (curl), with GlitchTip and Tempo behind pcm exec.
# bin/rails answers the smoke probe with $PROBE and records the forced error; GlitchTip's count
# goes up once it was reported. The IdP's redirect carries "sekrit" state: it must never show.
smoke_app() {
  mkdir -p "$HOME/shop/config" "$HOME/shop/bin"
  touch "$HOME/shop/config/application.rb"
  printf 'Rails.application.routes.draw do\n  mount Partitia::Cognito::Engine => "/login-here"\nend\n' > "$HOME/shop/config/routes.rb"
  : "${PROBE:=pt:slug\tshop\npt:service\tshop\npt:errors\ton\npt:cognito\thttp://localhost:9000/application/o/shop/\n}"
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
  touch "$REPORTED"
else
  echo "bin/rails $1 $2 $3 probe" >> "$CALLS"
  echo "boot noise"
  printf '%b' "$PROBE"
fi
EOF2
  chmod +x "$HOME/shop/bin/rails"
  stub curl <<'EOF2'
url="${*: -1}"
echo "curl $url" >> "$CALLS"
case "$url" in
  */up) printf '%s' "${UP_CODE:-200}" ;;
  */login) printf '%s\n' "${LOGIN:-302 http://localhost:9000/application/o/authorize/?client_id=shop&state=sekrit}" ;;
esac
EOF2
  stub pcm <<'EOF2'
case "$*" in
  "exec -s web glitchtip -- ./manage.py shell -c "*)
    echo "pcm exec glitchtip" >> "$CALLS"
    [[ "$*" == *"slug='shop'"* ]] || exit 3
    [[ -z "${GT_FAIL:-}" ]] || exit 1
    echo "Warning: noise"
    if [[ -n "${GT_COUNT:-}" ]]; then echo "pt:count $GT_COUNT"
    elif [[ -f "$REPORTED" ]]; then echo "pt:count 4"
    else echo "pt:count 3"; fi ;;
  "exec -s grafana telemetry -- wget -qO- "*)
    echo "pcm exec telemetry ${*: -1}" >> "$CALLS"
    if [[ -n "${TEMPO_EMPTY:-}" ]]; then echo '{"traces":[]}'
    else
      printf '{"traces":[{"traceID":"old","rootTraceName":"x","startTimeUnixNano":"1000"},{"traceID":"abc123","rootTraceName":"partitia_cognito.sessions_controller.login_start","startTimeUnixNano":"%s000000000"}]}\n' "$(( $(date +%s) + 5 ))"
    fi ;;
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
    printf '<dl><dd id="principal">urn:partitia:iam::abc:user/1 (root)</dd>\n<dd id="database">storage/development.sqlite3</dd></dl>\n' > "$out"
    printf '200' ;;
  *) printf '000' ;;
esac
EOF2
}

@test "smoke checks /up, the login redirect, an error in GlitchTip and a trace in Tempo" {
  smoke_app
  run --separate-stderr "$PT" smoke
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "/up"$'\t'"ok"$'\t'"200 from http://localhost:3000" ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"ok"$'\t'"302 to http://localhost:9000 (the issuer's host)" ]
  [ "${lines[2]}" = "error"$'\t'"ok"$'\t'"event in GlitchTip partitia/shop (3 -> 4)" ]
  [ "${lines[3]}" = "trace"$'\t'"ok"$'\t'"abc123 (partitia_cognito.sessions_controller.login_start) for service.name shop" ]
  [ "${#lines[@]}" -eq 4 ]
  [[ "$output$stderr" != *sekrit* ]]
  grep -qx "bin/rails runner -e development probe" "$CALLS"
  grep -q "^bin/rails runner -e development error [0-9]*-[0-9]*$" "$CALLS"
  grep -qx "curl http://localhost:3000/login-here/login" "$CALLS"
  # Tempo is asked for the service, inside the telemetry service (no published port)
  grep -q '^pcm exec telemetry http://tempo:3200/api/search?q=%7Bresource.service.name%3D%22shop%22%7D&' "$CALLS"
  # The count is taken before the error is reported
  [ "$(grep -m1 -nE '^(pcm exec glitchtip|bin/rails .* error)' "$CALLS" | cut -d: -f2)" = "pcm exec glitchtip" ]
  run env -u ANFS_TABLE "$PT" smoke --url http://127.0.0.1:4100/ --json
  [[ "$output" == '[{"check":"/up","status":"ok","detail":"200 from http://127.0.0.1:4100"},'* ]]
}

@test "smoke fails each check that does not hold, with what to do, and exits 1" {
  smoke_app
  UP_CODE=000 LOGIN="302 http://evil.example/authorize?state=sekrit" GT_COUNT=none TEMPO_EMPTY=1 \
    run --separate-stderr "$PT" smoke --timeout 0
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = "/up"$'\t'"fail"$'\t'"nothing at http://localhost:3000 (pt server; --url)" ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"fail"$'\t'"302 to http://evil.example, not the issuer's host http://localhost:9000" ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"no GlitchTip project partitia/shop (pt services)" ]
  [ "${lines[3]}" = "trace"$'\t'"fail"$'\t'"no trace for service.name shop in Tempo after 0s (pcm up telemetry)" ]
  [[ "$output$stderr" != *sekrit* ]]
  ! grep -q ' error ' "$CALLS"
  UP_CODE=503 LOGIN="200 " GT_FAIL=1 run --separate-stderr "$PT" smoke --timeout 0
  [ "${lines[0]}" = "/up"$'\t'"fail"$'\t'"503 from http://localhost:3000/up, not 200" ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"fail"$'\t'"200, not a 302 to the IdP" ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"GlitchTip did not answer (pcm exec glitchtip; pt services)" ]
}

@test "smoke waits for GlitchTip up to the timeout; error reporting off and no cognito are said" {
  smoke_app
  GT_COUNT=3 run --separate-stderr "$PT" smoke --timeout 1
  [ "$status" -eq 1 ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"no new event in GlitchTip partitia/shop after 1s (3 before)" ]
  [ "${lines[3]}" = "trace"$'\t'"ok"$'\t'"abc123 (partitia_cognito.sessions_controller.login_start) for service.name shop" ]
  : > "$CALLS"
  PROBE='pt:slug\tshop\npt:service\tshop\npt:errors\toff\n' run --separate-stderr "$PT" smoke
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "/auth/login"$'\t'"skip"$'\t'"no partitia-cognito in the app" ]
  [ "${lines[2]}" = "error"$'\t'"fail"$'\t'"error reporting is off in the app: no error_dsn (pt services)" ]
  ! grep -q 'glitchtip\| error ' "$CALLS"
}

@test "smoke refuses a URL that is not a base URL and a timeout that is not seconds" {
  smoke_app
  run "$PT" smoke --url http://localhost:3000/up
  [ "$status" -eq 64 ]
  [[ "$output" == *"not a base URL"* ]]
  run "$PT" smoke --timeout soon
  [ "$status" -eq 64 ]
  [ ! -s "$CALLS" ]
}

@test "smoke --login signs in through authentik's flow executor, claiming root, and shows no secret" {
  smoke_app
  login_curl
  run --separate-stderr "$PT" smoke --login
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
  PROBE='pt:slug\tshop\npt:service\tshop\npt:errors\ton\npt:cognito\thttp://localhost:9000/application/o/shop/\npt:tenanted\n'
  smoke_app
  login_curl
  run --separate-stderr "$PT" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"a multi-tenant app signs in on a tenant: --host <subdomain>.localhost" ]
  ! grep -q bootstrap "$CALLS"
  : > "$CALLS"
  ROOT_STATE=claimed BASE=http://acme.localhost:3000 run --separate-stderr "$PT" smoke --login --host acme.localhost --timeout 0
  [ "${lines[2]}" = "login"$'\t'"ok"$'\t'"akadmin signed in on http://acme.localhost:3000: /me urn:partitia:iam::abc:user/1 (root) in storage/development.sqlite3" ]
  grep -qx "bin/rails partitia:iam:bootstrap TENANT=acme (RAILS_ENV=development)" "$CALLS"
  grep -qx "curl http://acme.localhost:3000/login-here/login" "$CALLS"
  run "$PT" smoke --login --host 'acme.localhost/x'
  [ "$status" -eq 64 ]
}

@test "smoke in a multi-tenant app: the apex login is a 404; --host checks a tenant's redirect" {
  PROBE='pt:slug\tshop\npt:service\tshop\npt:errors\ton\npt:cognito\thttp://localhost:9000/application/o/shop/\npt:tenanted\n'
  smoke_app
  LOGIN="404 " run --separate-stderr "$PT" smoke --timeout 0
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"ok"$'\t'"404 on the apex: no sign-in there (--host <subdomain>.localhost checks a tenant's)" ]
  grep -qx "curl http://localhost:3000/login-here/login" "$CALLS"
  run --separate-stderr "$PT" smoke --timeout 0
  [ "$status" -eq 1 ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"fail"$'\t'"302 on the apex, not a 404: a multi-tenant app's apex is no sign-in (partitia-tenanted)" ]
  : > "$CALLS"; rm -f "$REPORTED"
  run --separate-stderr "$PT" smoke --host acme.localhost --timeout 0
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "/login-here/login"$'\t'"ok"$'\t'"302 to http://localhost:9000 (the issuer's host)" ]
  grep -qx "curl http://acme.localhost:3000/login-here/login" "$CALLS"
  [[ "$output$stderr" != *sekrit* ]]
}

@test "smoke --login fails on a wrong password, a refused sign-in or no bootstrap task" {
  smoke_app
  login_curl
  PARTITIA_LOGIN_PASSWORD=nope run --separate-stderr "$PT" smoke --login --timeout 0
  [ "$status" -eq 1 ]
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"authentik refused akadmin's password (password)" ]
  ! grep -q "printenv" "$CALLS"
  CALLBACK_TO=http://localhost:3000/ run --separate-stderr "$PT" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"/login-here/callback sent us to http://localhost:3000/, not /me: the sign-in was refused (log/development.log)" ]
  ROOT_STATE=broken run --separate-stderr "$PT" smoke --login --timeout 0
  [ "${lines[2]}" = "login"$'\t'"fail"$'\t'"bin/rails partitia:iam:bootstrap failed (partitia-iam with the task?)" ]
  [[ "$output$stderr" != *sekrit* ]]
}

@test "smoke without --login signs in nowhere" {
  smoke_app
  run --separate-stderr "$PT" smoke
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
  ! grep -q 'bootstrap\|printenv' "$CALLS"
}
