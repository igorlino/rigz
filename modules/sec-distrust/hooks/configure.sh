#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# The check of sec-audit calls a compromised root in the trust of the system a fault, so setup
# must be able to end it. A new Ubuntu still trusts the two roots: this hook runs the command of
# the module, which takes them out of the bundle of the system and keeps the original beside it
# (rigz sec distrust -r puts it back).
# On macOS the command also writes trust settings to the keychain of the system, which is more
# than a setup does without being asked: there the hook changes nothing.
if ! platform_is_linux; then
    hook_exit ok "on this system the distrust is a command of its own: {{run: rigz sec distrust}}"
fi

distrust=("$BASH" "$RIGZ_MODULE_DIR/distrust.sh")
# The state of the files is the judge here; the probe against the test hosts belongs to the audit.
if RIGZ_SKIP_LIVE_TLS=1 "${distrust[@]}" --check >/dev/null 2>&1; then
    hook_exit ok "the compromised roots are not trusted"
fi
if ! elevation_ready; then
    hook_exit needs-person "the system still trusts the compromised roots, and taking them out needs root" "rigz sec distrust"
fi
rc=0
RIGZ_SKIP_LIVE_TLS=1 "${distrust[@]}" || rc=$?
if [[ "$rc" -eq 3 ]]; then
    hook_exit needs-person "the system still trusts the compromised roots, and taking them out needs root" "rigz sec distrust"
fi
if [[ "$rc" -ne 0 ]] || ! RIGZ_SKIP_LIVE_TLS=1 "${distrust[@]}" --check; then
    hook_exit failed "the compromised roots could not be taken out of the trust of the system" "rigz sec distrust"
fi
hook_exit changed "the compromised roots are out of the trust of the system"
