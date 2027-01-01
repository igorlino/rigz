#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# Caveman is installed on request (rigz ai caveman -i). Where it is, the install runs again, so
# that the rule of each agent is in the place that the agent reads today.
if [[ ! -f "$HOME/.agents/skills/caveman/SKILL.md" ]]; then
    hook_exit ok "Caveman is not installed (install it: {{run: rigz ai caveman -i}})"
fi
hook_run "the Caveman rules are set" \
    "the Caveman rules could not be set" "rigz ai caveman -i" \
    "$BASH" "$RIGZ_MODULE_DIR/caveman.sh" --install
