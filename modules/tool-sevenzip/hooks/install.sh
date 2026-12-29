#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# 7-Zip (7zz) unpacks password-protected .7z and .zip archives (rigz tool sevenzip -x).

# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

hook_run "7-Zip is installed" \
    "7-Zip could not be installed" "rigz tool sevenzip -i" \
    "$BASH" "$RIGZ_MODULE_DIR/sevenzip.sh" --install
