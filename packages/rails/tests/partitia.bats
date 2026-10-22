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
  unset PARTITIA_SECRETS_STORE PARTITIA_FNOX_PROVIDER PCM_CONFIG_HOME PCM_CONTAINERS_HOME
  unset PARTITIA_CONFIG_HOME PARTITIA_DATA_HOME PARTITIA_STATE_HOME PARTITIA_CACHE_HOME
  export HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
  export ANFS_LOG=off ANFS_TABLE=tsv
  CALLS="$BATS_TEST_TMPDIR/calls"
  export CALLS
  stub rails <<'EOF'
echo "rails $*" >> "$CALLS"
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
