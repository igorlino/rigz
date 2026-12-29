#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# RTK is installed on request. Where it is, its hooks are written again, so that a new version of
# an agent finds them.
if ! command -v rtk &>/dev/null; then
    hook_exit ok "RTK is not installed"
fi
# RIGZ_RTK_BRIEF=1: the hooks only, without the telemetry report and the savings table.
hook_run "the RTK hooks are set" \
    "the RTK hooks could not be set" "rigz ai rtk -S" \
    env RIGZ_RTK_BRIEF=1 "$BASH" "$RIGZ_MODULE_DIR/rtk.sh" --setup
