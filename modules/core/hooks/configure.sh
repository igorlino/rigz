#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"

# The one block in ~/.zshrc evaluates `rigz shell init zsh`, which loads the shell file of every
# enabled module. The block holds no path. The environment lines (1Password biometric unlock,
# the direnv hook) are in modules/core/shell/init.zsh.
platform_is_linux && ensure_brew_in_path
before="$(shell_block_state)"
shell_block_install
echo "  ✅  $(shell_zshrc) evaluates 'rigz shell init zsh' in one managed block"
if command -v brew &>/dev/null; then
    brew analytics off 2>/dev/null || true
    echo "  ✅  Disabled Homebrew analytics (brew analytics off)"
fi
if ! command -v rigz &>/dev/null; then
    echo "  ⚠️  rigz is not on PATH: the block and the shims do nothing until it is"
    hook_exit failed "the startup block is written, and rigz is not on PATH: install it, or put the folder of the binary on PATH" "brew trust --formula igorlino/tap/rigz && brew install igorlino/tap/rigz"
fi
# The command name of each overlay that asks for one: a shim of justz on files of rigz. A name
# that cannot be given is told and does not stop the setup: the commands work as "rigz ...".
if [[ -n "${RIGZ_BIN:-}" ]]; then
    "$RIGZ_BIN" overlay names | grep -v '^No overlay asks' || true
fi
echo "  ℹ️  Open a new terminal, or run 'exec zsh', to load what rigz adds to the shell."
if [[ "$before" == ok ]]; then
    hook_exit ok "the startup block is in place"
fi
hook_exit changed "wrote the startup block to $(shell_zshrc)"
