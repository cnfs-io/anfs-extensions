# cnfs.sh — cnfs's portable shell integration.
# Sourced by both the bash and the zsh rc; the completion lives in .config/{zsh,bash}/20-tools/cnfs.*

command -v cnfs >/dev/null 2>&1 || return 0

# `cnfs cd` goes through _anfs_cd (core's sh/10-lib/anfs.sh) to what `cnfs path` prints. `new` and
# `engine new` write what they made to CNFS_CD_FILE, and this follows it there.
cnfs() {
  case "${1:-}" in
    cd)
      shift
      _anfs_cd cnfs "" "$@"
      ;;
    new|engine)
      local _cnfs_file _cnfs_rc _cnfs_dir
      _cnfs_file=$(mktemp "${TMPDIR:-/tmp}/cnfs-cd.XXXXXX") || return 1
      CNFS_CD_FILE="$_cnfs_file" command cnfs "$@"
      _cnfs_rc=$?
      _cnfs_dir=$(cat "$_cnfs_file" 2>/dev/null)
      rm -f "$_cnfs_file"
      [ "$_cnfs_rc" -eq 0 ] && [ -n "$_cnfs_dir" ] && builtin cd -- "$_cnfs_dir"
      return "$_cnfs_rc"
      ;;
    *)
      command cnfs "$@"
      ;;
  esac
}
