# partitia.zsh — the portable part is .config/sh/partitia.sh

command -v partitia >/dev/null 2>&1 || return 0

(( $+functions[zcomp] )) && zcomp partitia
