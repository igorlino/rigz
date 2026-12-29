#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# lazygit is a git client for the terminal.
# rigz doctor asks for lazygit, so rigz setup installs it: the two agree on what the module needs.

# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

hook_run "lazygit is installed" \
    "lazygit could not be installed" "rigz tool lazygit -i" \
    "$BASH" "$RIGZ_MODULE_DIR/lazygit.sh" --install
