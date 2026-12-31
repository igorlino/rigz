#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# The check of the module is the check of its command.
# The CLI and its accounts are steps of a person: an install from 1Password, a sign-in, an unlock.
# So a missing one waits for the person, and is no fault that rigz setup could repair.
if "$BASH" "$RIGZ_MODULE_DIR/op.sh" --check; then
    hook_exit ok "the 1Password CLI has its accounts"
fi
if ! command -v op &>/dev/null; then
    # On WSL2 the CLI is op.exe of the Windows host, and ~/.local/bin/op starts it. A CLI that is
    # there without that shim was installed after the last rigz setup, or by this one.
    if find_op_exe >/dev/null; then
        hook_exit needs-person "the 1Password CLI is installed on Windows, and this shell has no op command for it" \
            "rigz setup tool-wsl"
    fi
    hook_exit needs-person "the 1Password CLI is not installed" "rigz tool op -c"
fi
hook_exit needs-person "the 1Password CLI has no account, or its app is locked" "rigz tool op -c"
