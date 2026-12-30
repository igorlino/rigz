# modules/core/shell/init.zsh — what rigz adds to an interactive zsh. `rigz shell init zsh` prints a guarded
# `source` line for this file, and the one managed block in ~/.zshrc evaluates that output.
# No other startup line belongs to rigz, and this file holds no path into the repository.
#
# Keep every line safe to run twice and quick: it runs at the start of every shell.
# `rigz shell init zsh --time` prints how long this file takes.

# The shims of rigz (s-<agent>, sbx-<agent>, dc-<agent>) are in ~/.local/bin.
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) export PATH="$HOME/.local/bin:$PATH" ;;
esac

# 1Password CLI: unlock through the desktop app (Touch ID, Windows Hello), not a typed password.
export OP_BIOMETRIC_UNLOCK_ENABLED=true

# Homebrew: no analytics.
export HOMEBREW_NO_ANALYTICS=1

# direnv: load the .envrc of a folder, when direnv is installed.
if (( $+commands[direnv] )); then
    eval "$(direnv hook zsh)"
fi
