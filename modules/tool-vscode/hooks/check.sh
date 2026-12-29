#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# VS Code is an app of the catalog, so a machine can be without it. The check of the command runs
# only when the editor is there.
if ! command -v code &>/dev/null \
    && [[ ! -x "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" ]] \
    && [[ ! -x "/mnt/c/Program Files/Microsoft VS Code/bin/code" ]]; then
    hook_exit ok "VS Code is not installed"
fi
hook_run "the code command, the settings and the curated extensions are there" \
    "the code command, a setting or a curated extension is missing" "rigz setup tool-vscode" \
    "$BASH" "$RIGZ_MODULE_DIR/vscode.sh" --check
