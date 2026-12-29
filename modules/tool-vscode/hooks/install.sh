#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

# VS Code is an app of the catalog, so a machine can be without it.
if ! command -v code &>/dev/null \
    && [[ ! -x "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" ]] \
    && [[ ! -x "/mnt/c/Program Files/Microsoft VS Code/bin/code" ]]; then
    hook_exit ok "VS Code is not installed"
fi

hook_run "the code command is linked" \
    "the code command is not linked" "rigz tool vscode -i" \
    "$BASH" "$RIGZ_MODULE_DIR/vscode.sh" --install
