# cnfs.zsh — the portable part is .config/sh/20-tools/cnfs.sh

command -v cnfs >/dev/null 2>&1 || return 0

(( $+functions[zcomp] )) && zcomp cnfs
