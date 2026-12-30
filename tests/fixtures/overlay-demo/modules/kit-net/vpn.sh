#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/kit-net/vpn.sh
# A command of the overlay fixture: it prints one fixed line, and reaches nothing.
for arg in "$@"; do
    case "$arg" in
        -h | --help) echo "Usage: rigz net vpn [-c]"; exit 0 ;;
        -c | --check) echo "vpn: connected"; exit 0 ;;
        *) echo "vpn: unknown argument: $arg" >&2; exit 2 ;;
    esac
done
echo "vpn: connected"
