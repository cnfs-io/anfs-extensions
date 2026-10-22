# partitia.sh — portable (bash and zsh); cnfs Rails tooling: the templates in ~/.config/rails
# and the ra helpers, which the partitia CLI (pt) replaces. Generic Rails helpers
# (rails_app_dir, ras, ral, rg...) are stack/rails's rails.sh.

alias pt="partitia"

# apply a template to an existing rails app/plugin
rat() {
  local templates_dir="${XDG_CONFIG_HOME}/rails/templates"

  if [[ "${1:-}" == "ls" ]]; then
    shift
    echo "$templates_dir"
    ls "$@" "$templates_dir"
    return $?
  fi

  local template="main"
  if [[ -n "${1:-}" && "$1" != -* ]]; then
    template="$1"
    shift
  fi

  ( cd "$(rails_app_dir)" && rails app:template LOCATION="${templates_dir}/${template}.rb" "$@" )
}

# NOTE: no gem defines app:db:clobber yet (planned for cnfs_dev)
alias rdbc="rails app:db:clobber"

# Generate a rails engine with the cnfs templates
alias rpn="rails plugin new -T --rc ~/.config/rails/railsrc"
# Generate a rails engine with bundled Rails application for testing
alias rpnf="rpn --full --dummy-path=spec/dummy"
# Generate mountable isolated engine - implies full; adds isolate_namespace to engine.rb
alias rpnm="rpnf --mountable"

# Every defined function name, one per line
_ra_functions() {
  if [[ -n "${ZSH_VERSION:-}" ]]; then
    print -rl -- ${(k)functions}
  else
    compgen -A function
  fi
}

# Main dispatcher: ra <subcommand> runs _ra_<subcommand>, or the one _ra_* it is a prefix of
ra() {
  if [[ $# -eq 0 ]]; then
    echo "Usage: ra <subcommand> [args...]" >&2
    return 1
  fi

  local subcmd="$1"
  shift

  if typeset -f "_ra_${subcmd}" > /dev/null; then
    "_ra_${subcmd}" "$@"
    return $?
  fi

  local fn matches="" count=0
  while IFS= read -r fn; do
    case "$fn" in
      _ra_functions) ;;
      _ra_"${subcmd}"*) matches="${matches:+$matches }$fn"; count=$((count + 1)) ;;
    esac
  done <<EOF
$(_ra_functions)
EOF

  if [[ $count -eq 1 ]]; then
    "$matches" "$@"
  elif [[ $count -gt 1 ]]; then
    echo "Ambiguous command '$subcmd'. Matches: $(printf '%s\n' "$matches" | sed 's/_ra_//g')" >&2
    return 1
  else
    echo "Unknown command '$subcmd'" >&2
    return 1
  fi
}

_ra_log() {
  ral "$@"
}

# Dust implementation
_ra_dust() {
  local base_name="dust"
  local force=false
  local OPTIND opt app_name xdg_config config_file target_dir

  while getopts "n:f" opt; do
    case "${opt}" in
      n)
        base_name="${OPTARG}"
        ;;
      f)
        force=true
        ;;
      \?)
        echo "Usage: ra dust [-f] [-n name] [suffix]" >&2
        return 1
        ;;
    esac
  done
  shift $((OPTIND - 1))

  app_name="${base_name}${1:-}"

  # Check XDG_CONFIG_HOME for target directory
  xdg_config="${XDG_CONFIG_HOME:-$HOME/.config}"
  config_file="${xdg_config}/rails/dust"

  if [[ -f "$config_file" ]]; then
    target_dir=$(head -n 1 "$config_file" | xargs)
    if [[ -n "$target_dir" && -d "$target_dir" ]]; then
      cd "$target_dir" || return 1
    fi
  fi

  if [[ -e "$app_name" ]]; then
    if [[ "$force" == true ]]; then
      rm -rf "$app_name"
    else
      echo "Warning: '$app_name' already exists. Use -f to force removal." >&2
      return 1
    fi
  fi

  # Run shell file if present, otherwise generate Rails app
  if [[ -f "${app_name}.sh" ]]; then
    . "./${app_name}.sh"
  else
    rails new "$app_name" || return 1
  fi

  if [[ -d "$app_name" ]]; then
    cd "$app_name" || return 1
  fi
}
