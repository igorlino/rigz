#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# modules/tool-chrome/chrome.sh
# Entry script of `rigz tool chrome`. Chrome runs on macOS itself, and on the Windows host under WSL2, so profiles,
# policies and paths differ per system.
# The command and its help are the part of this system: chrome.macos.sh or chrome.linux.sh.

part="$RIGZ_ROOT/modules/tool-chrome/chrome.$(platform_os).sh"
if [[ ! -f "$part" ]]; then
    echo "error: rigz tool chrome has no part for this system" >&2
    exit 1
fi
exec "$BASH" "$part" "$@"
