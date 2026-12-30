#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# This source's blueprints: each against its contract (pim validate), then each implementation in
# a copy, as anfs's pim.bats does for its own: tofu fmt, init, validate and its tofu test suite, on
# the mock provider. No account and no credential; the providers come from the OpenTofu registry.
#   bats tests/blueprints.bats </dev/null

setup_file() {
  # the OpenTofu pim pins, through mise as pim runs it
  export TOFU_VERSION=1.13.9
  export TF_PLUGIN_CACHE_DIR="$BATS_FILE_TMPDIR/plugins"
  mkdir -p "$TF_PLUGIN_CACHE_DIR"
}

setup() {
  SRC="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
}

tofu_in() {
  local dir="$1"
  shift
  run env -u TF_CLI_ARGS -u TF_DATA_DIR mise x "opentofu@$TOFU_VERSION" -- tofu -chdir="$dir" "$@" -no-color
  [ "$status" -eq 0 ] || { echo "$d: tofu $*: $output"; return 1; }
}

@test "every blueprint keeps its contract: pim validate, a warning failing too" {
  command -v pim >/dev/null || skip "no pim (ppm install anfs/pim)"
  local d
  for d in "$SRC"/blueprints/*/; do
    run pim validate --strict "$d"
    [ "$status" -eq 0 ] || { echo "$d: $output"; return 1; }
  done
}

@test "every implementation: tofu fmt, init and validate pass, and its tofu test suite" {
  command -v mise >/dev/null || skip "no mise (it runs OpenTofu)"
  local d v="$BATS_TEST_TMPDIR/v" n=0
  for d in "$SRC"/blueprints/*/*/; do
    compgen -G "$d*.tf" >/dev/null || continue
    [ -d "${d}tests" ] || { echo "$d has no tests/"; return 1; }
    rm -rf "$v" && mkdir -p "$v" && cp -R "$d"*.tf "${d}tests" "$v/"
    tofu_in "$v" fmt -check -recursive
    tofu_in "$v" init -backend=false -input=false
    tofu_in "$v" validate
    tofu_in "$v" test
    n=$((n + 1))
  done
  [ "$n" -ge 1 ]
}
