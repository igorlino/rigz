#!/usr/bin/env bash
# List stopped Docker Sandboxes across the machine; pass -f/--force to remove them.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx prune [OPTIONS]

List stopped Docker Sandboxes across the machine (pass -f, --force to remove them).

Options:
  -a, --all       Include all stopped sandboxes regardless of age
  -f, --force     Actually remove stopped sandboxes (defaults to --dry-run)
  -n, --dry-run   List stopped sandboxes without removing them (default)
  -h, --help      Show this help message
EOF
}

force=0
declare -a pass_flags=()

for arg in "$@"; do
    case "$arg" in
        -h|--help)
            show_usage
            exit 0
            ;;
        -f|--force)
            force=1
            pass_flags+=("$arg")
            ;;
        -n|--dry-run)
            pass_flags+=(--dry-run)
            ;;
        *)
            pass_flags+=("$arg")
            ;;
    esac
done

if [[ "$force" -eq 1 ]]; then
    sbx prune "${pass_flags[@]}"
else
    sbx prune --dry-run "${pass_flags[@]}"
    echo "Re-run with 'rigz sbx prune -f -a' to remove."
fi
