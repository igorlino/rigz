#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"

# Removes the block from ~/.zshrc. Homebrew packages (gik included: brew uninstall gik) stay.
if [[ "$(shell_block_state)" == missing ]]; then
    hook_exit ok "the startup block is not there"
fi
shell_block_remove
echo "  ✅  Removed the rigz block from $(shell_zshrc)"
echo "  ℹ️  Run 'exec zsh' to drop what rigz added to this shell."
hook_exit changed "removed the startup block from $(shell_zshrc)"
