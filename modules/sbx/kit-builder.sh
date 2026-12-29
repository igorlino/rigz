#!/usr/bin/env bash
# Create or verify the OCI-capable buildx builder required by v3 sandbox kits.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

BUILDER_NAME="sbx-kits"
dry_run=0

show_usage() {
    cat <<'EOF'
Usage: rigz sbx kit-builder [OPTIONS]

Create the repo-scoped OCI-capable buildx builder required by v3 sandbox kits.

Options:
  -c, --check     Check whether the OCI-capable buildx builder exists
  -n, --dry-run   Print buildx commands without executing
  -h, --help      Show this help message
EOF
}

action="create"
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            action="check"
            shift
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

if [[ "$dry_run" -eq 1 ]]; then
    echo "docker buildx create --name $BUILDER_NAME --driver docker-container"
    exit 0
fi

if ! docker info >/dev/null 2>&1; then
    echo "❌ Docker daemon not reachable. Start Docker Desktop first." >&2
    exit 1
fi

if [[ "$action" == "check" ]]; then
    if docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
        printf "  ✅  buildx builder '%s' exists\n" "$BUILDER_NAME"
        exit 0
    else
        printf "  ❌  buildx builder '%s' not found (run: rigz sbx kit-builder)\n" "$BUILDER_NAME" >&2
        exit 1
    fi
fi

if docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
    printf "  ✅  buildx builder '%s' already exists.\n" "$BUILDER_NAME"
else
    echo "  → Creating buildx builder '$BUILDER_NAME' (docker-container driver)..."
    docker buildx create --name "$BUILDER_NAME" --driver docker-container >/dev/null
    printf "  ✅  Created buildx builder '%s'.\n" "$BUILDER_NAME"
fi
