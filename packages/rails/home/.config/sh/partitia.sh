# partitia.sh — partitia's portable shell integration.
# Sourced by both the bash and the zsh rc; the completion lives in .config/{zsh,bash}/partitia.*

command -v partitia >/dev/null 2>&1 || return 0

alias pt="partitia"

# `partitia cd` goes through _anfs_cd (core's anfs.sh) to what `partitia path` prints. `new` and
# `engine new` write what they made to PARTITIA_CD_FILE, and this follows it there.
partitia() {
  case "${1:-}" in
    cd)
      shift
      _anfs_cd partitia "" "$@"
      ;;
    new|engine)
      local _pt_file _pt_rc _pt_dir
      _pt_file=$(mktemp "${TMPDIR:-/tmp}/partitia-cd.XXXXXX") || return 1
      PARTITIA_CD_FILE="$_pt_file" command partitia "$@"
      _pt_rc=$?
      _pt_dir=$(cat "$_pt_file" 2>/dev/null)
      rm -f "$_pt_file"
      [ "$_pt_rc" -eq 0 ] && [ -n "$_pt_dir" ] && builtin cd -- "$_pt_dir"
      return "$_pt_rc"
      ;;
    *)
      command partitia "$@"
      ;;
  esac
}
