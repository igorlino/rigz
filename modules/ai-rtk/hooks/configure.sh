#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# RTK is installed on request (rigz ai rtk -i). When it is there, its hooks are set for each agent.
if ! command -v rtk &>/dev/null; then
    hook_exit ok "RTK is not installed (install it: {{run: rigz ai rtk -i}})"
fi
hook_run "the RTK hooks are set" \
    "the RTK hooks could not be set" "rigz ai rtk -S" \
    "$BASH" "$RIGZ_MODULE_DIR/rtk.sh" --setup
