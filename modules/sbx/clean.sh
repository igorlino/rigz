#!/usr/bin/env bash
# Remove the Docker Sandbox for the current repository and free its 10 GiB volume.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx clean [OPTIONS]

Remove the Docker Sandbox for the current repository and free its 10 GiB volume.

Options:
  -a, --agent <agent>   Agent sandbox to remove (claude|codex|agy|copilot|all; default: all)
  -n, --dry-run         Print sbx rm commands without executing
  -h, --help            Show this help message
EOF
}

agent="all"
dry_run=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -a|--agent)
            agent="${2:-}"
            shift 2
            ;;
        -n|--dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

work_dir="$(pwd -P)"
case "$agent" in
    antigravity) agents=("agy") ;;
    claude|codex|agy|copilot) agents=("$agent") ;;
    all) agents=(claude codex agy copilot) ;;
    *) echo "❌ Unsupported agent '$agent' (expected: claude, codex, agy, copilot, or all)" >&2; exit 1 ;;
esac

for ag in "${agents[@]}"; do
    sbx_name="$(sbx_sandbox_name "$ag" "$work_dir")"
    if [[ "$dry_run" -eq 1 ]]; then
        echo "sbx rm -f $sbx_name"
    else
        sbx rm -f "$sbx_name" 2>/dev/null && printf "  ✅  Removed %s\n" "$sbx_name" || true
    fi
done
