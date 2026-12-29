#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# modules/tool-vscode/vscode.sh
# Entry script of `rigz tool vscode`. VS Code runs on macOS itself, and on the Windows host with a server in WSL2,
# so settings, extensions and paths differ per system.
# The command and its help are the part of this system: vscode.macos.sh or vscode.linux.sh.

part="$RIGZ_ROOT/modules/tool-vscode/vscode.$(platform_os).sh"
if [[ ! -f "$part" ]]; then
    echo "error: rigz tool vscode has no part for this system" >&2
    exit 1
fi
exec "$BASH" "$part" "$@"
