#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# Go comes from the Brewfile; this puts ~/go/bin (go install, govulncheck) on PATH.

# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

hook_run "Go and its bin folder on PATH are set" \
    "Go could not be configured" "rigz tool go -i" \
    "$BASH" "$RIGZ_MODULE_DIR/go.sh" --install
