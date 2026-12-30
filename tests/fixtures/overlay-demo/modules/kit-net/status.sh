#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/kit-net/status.sh
# A command of the overlay fixture: it prints one fixed state, and reaches nothing.
json=0
for arg in "$@"; do
    case "$arg" in
        -h | --help) echo "Usage: rigz net status [-j]"; exit 0 ;;
        -j | --json) json=1 ;;
        *) echo "status: unknown argument: $arg" >&2; exit 2 ;;
    esac
done
if [[ "$json" -eq 1 ]]; then
    echo '{"schema": 1, "gateway": "up"}'
else
    echo "gateway: up"
fi
