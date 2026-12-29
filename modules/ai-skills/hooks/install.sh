#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# The bundled skills and the external ones: one copy in ~/.agents/skills, with ~/.claude/skills
# linked to it and duplicate Codex copies removed.
hook_run "the bundled and the external skills are installed" \
    "a skill could not be installed" "rigz ai skills -i" \
    "$BASH" "$RIGZ_MODULE_DIR/skills.sh" --install
