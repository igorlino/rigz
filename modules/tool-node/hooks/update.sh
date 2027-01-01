#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
# shellcheck source=lib/pkgdiff.sh
source "$RIGZ_LIB/pkgdiff.sh"
trap 'report_cleanup' EXIT

# Node.js LTS through nvm, then the global npm packages.
report_section "rigz update tool-node"
echo "==> Updating Node.js LTS (nvm) & global npm packages..."
if "$BASH" "$RIGZ_MODULE_DIR/node.sh" --lts; then
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    set +u
    if [[ -s "$NVM_DIR/nvm.sh" ]]; then
        # shellcheck disable=SC1091
        source "$NVM_DIR/nvm.sh"
    elif [[ -s "/opt/homebrew/opt/nvm/nvm.sh" ]]; then
        # shellcheck disable=SC1091
        source "/opt/homebrew/opt/nvm/nvm.sh"
    fi
    set -u
    if command -v npm &>/dev/null; then
        npm_before="$(npm_globals)"
        if platform_is_linux; then
            # No install script of a package runs on Linux; the native binary of Claude Code is
            # then put in place by hand.
            try_step "npm update -g" npm update -g --ignore-scripts
            note_npm_changes "$npm_before" "$(npm_globals)"
            ensure_claude_native_binary || true
        else
            try_step "npm update -g" npm update -g
            note_npm_changes "$npm_before" "$(npm_globals)"
        fi
    fi
else
    hook_say "  ⚠️  nvm not configured yet (run: {{run: rigz setup tool-node}})."
    note_failure "Node.js LTS (nvm)" "rigz setup tool-node"
fi
report_hook_result "Node.js LTS and the global npm packages are up to date"
