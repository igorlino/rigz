#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
# Only the person knows their name and address: a step for them, not a fault of the machine.
if command -v git &>/dev/null && { [[ -z "$(git config --global --get user.name 2>/dev/null || true)" ]] || [[ -z "$(git config --global --get user.email 2>/dev/null || true)" ]]; }; then
    hook_exit needs-person "git has no user.name or no user.email" \
        "git config --global user.name 'Your Name' && git config --global user.email 'you@example.com'"
fi
hook_run "git signs and connects through the 1Password agent" \
    "git or SSH is not set for the 1Password agent" "rigz setup tool-git" \
    "$BASH" "$RIGZ_MODULE_DIR/git.sh" --check
