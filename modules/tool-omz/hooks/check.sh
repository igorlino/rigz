#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "Oh My Zsh, the prompt and the plugins are there" \
    "Oh My Zsh, the prompt or a plugin is missing" "rigz setup tool-omz" \
    "$BASH" "$RIGZ_MODULE_DIR/omz.sh" --check
