#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# eza lists files; its aliases are the lines that the configure hook writes.
# rigz doctor asks for eza, so rigz setup installs it: the two agree on what the module needs.

# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

hook_run "eza is installed" \
    "eza could not be installed" "rigz tool eza -i" \
    "$BASH" "$RIGZ_MODULE_DIR/eza.sh" --install
