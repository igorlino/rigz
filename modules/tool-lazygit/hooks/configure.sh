#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# The tool itself comes from the Brewfile; this hook writes its shell lines.
hook_run "the lazygit alias and pager are set" \
    "the lazygit alias and pager could not be set" "rigz tool lazygit -a" \
    "$BASH" "$RIGZ_MODULE_DIR/lazygit.sh" --aliases
