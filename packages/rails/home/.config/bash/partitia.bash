# partitia.bash — the portable part is .config/sh/partitia.sh

# Only function definitions and a `complete`, so re-sourcing on _ppm_shell_reload is harmless
command -v partitia >/dev/null 2>&1 && eval "$(command partitia completion bash)"
