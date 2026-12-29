#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "lazygit, its alias and its pager are set" \
    "lazygit, its alias or its pager is missing" "rigz setup tool-lazygit" \
    "$BASH" "$RIGZ_MODULE_DIR/lazygit.sh" --check
