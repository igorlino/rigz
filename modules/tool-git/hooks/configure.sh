#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# The 1Password SSH agent for git: IdentityAgent in ~/.ssh/config, commit signing and the git
# defaults. Without the 1Password CLI there is no agent to point at.
if ! command -v op &>/dev/null && ! command -v op.exe &>/dev/null; then
    hook_exit ok "the 1Password CLI is not installed, so git stays as it is"
fi
hook_run "git signs and connects through the 1Password agent" \
    "git could not be set for the 1Password agent" "rigz tool git -g" \
    "$BASH" "$RIGZ_MODULE_DIR/git.sh" --setup-1password
