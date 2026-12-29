#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
# The CLI and its accounts are steps of a person: an install from 1Password, a sign-in, an unlock.
# So a missing one waits for the person, and is no fault that rigz setup could repair.
if "$BASH" "$RIGZ_MODULE_DIR/op.sh" --check; then
    hook_exit ok "the 1Password CLI has its accounts"
fi
if ! command -v op &>/dev/null && ! command -v op.exe &>/dev/null; then
    hook_exit needs-person "the 1Password CLI is not installed" "rigz tool op -c"
fi
hook_exit needs-person "the 1Password CLI has no account, or its app is locked" "rigz tool op -c"
