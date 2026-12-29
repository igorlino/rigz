#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
hook_run "the bundled skills are removed" \
    "a bundled skill could not be removed" "rigz ai skills -u" \
    "$BASH" "$RIGZ_MODULE_DIR/skills.sh" --uninstall
