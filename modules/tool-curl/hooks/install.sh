#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# The curl of Homebrew is newer than that of the system, and it does not take its place.
# rigz doctor asks for the curl of Homebrew, so rigz setup installs it: the two agree on what the module needs.

# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

hook_run "the curl of Homebrew is installed" \
    "the curl of Homebrew could not be installed" "rigz tool curl -i" \
    "$BASH" "$RIGZ_MODULE_DIR/curl.sh" --install
