#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# Oh My Zsh, the Powerlevel10k prompt and the custom plugins.
hook_run "Oh My Zsh, the prompt and the plugins are installed" \
    "Oh My Zsh, the prompt or a plugin could not be installed" "rigz tool omz -i" \
    "$BASH" "$RIGZ_MODULE_DIR/omz.sh" --install
