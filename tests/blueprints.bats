#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# This source's blueprints: each against its contract (pim validate), then each implementation in
# a copy, as anfs's pim.bats does for its own: tofu fmt, init, validate and its tofu test suite, on
# the mock provider. No account and no credential; the providers come from the OpenTofu registry,
# RWS's, which is in none yet, from its release on GitHub, checked against its sums.
#   bats tests/blueprints.bats </dev/null

setup_file() {
  # the OpenTofu pim pins, through mise as pim runs it
  export TOFU_VERSION=1.13.9
  export TF_PLUGIN_CACHE_DIR="$BATS_FILE_TMPDIR/plugins"
  mkdir -p "$TF_PLUGIN_CACHE_DIR"
  rws_mirror 0.3.0
}

# RWS's provider in a mirror of this run's own, and a CLI config that names it (its README, Install)
rws_mirror() {
  local version="$1" os arch zip url mirror="$BATS_FILE_TMPDIR/mirror"
  local dir="$mirror/registry.opentofu.org/rws-io/rws"
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "$(uname -m)" in arm64 | aarch64) arch=arm64 ;; *) arch=amd64 ;; esac
  zip="terraform-provider-rws_${version}_${os}_${arch}.zip"
  url="https://github.com/rws-io/terraform-provider-rws/releases/download/v$version"
  mkdir -p "$dir"
  curl -fsSL --max-time 60 -o "$dir/$zip" "$url/$zip"
  curl -fsSL --max-time 60 -o "$BATS_FILE_TMPDIR/sums" "$url/terraform-provider-rws_${version}_SHA256SUMS"
  (cd "$dir" && grep -F "  $zip" "$BATS_FILE_TMPDIR/sums" | shasum -a 256 -c - >/dev/null)
  export TF_CLI_CONFIG_FILE="$BATS_FILE_TMPDIR/tofurc"
  cat >"$TF_CLI_CONFIG_FILE" <<EOF
provider_installation {
  filesystem_mirror {
    path    = "$mirror"
    include = ["registry.opentofu.org/rws-io/*"]
  }
  direct {
    exclude = ["registry.opentofu.org/rws-io/*"]
  }
}
EOF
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
