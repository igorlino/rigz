#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "the bundled and the external skills are installed, in one copy" \
    "a skill is missing, old or installed twice" "rigz setup ai-skills" \
    "$BASH" "$RIGZ_MODULE_DIR/skills.sh" --check
