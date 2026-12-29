#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# ~/.local/bin/op starts op.exe of the Windows host and forwards the OP_* variables. A shim that
# an old install wrote is refreshed; an op that somebody else put there is never replaced.
"$BASH" "$RIGZ_MODULE_DIR/op-shim.sh" || true

# Windows user environment variables that fix a Windows desktop app. A value that the user set to
# something else is kept. Skipped with RIGZ_SETUP_SKIP_INSTALLS=1, so that a test run never writes
# to the real Windows environment.
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]]; then
    "$BASH" "$RIGZ_MODULE_DIR/win-env.sh" || true
fi
hook_exit ok "the op shim and the Windows user variables are set"
