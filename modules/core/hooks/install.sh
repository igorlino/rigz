#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/brew-trust.sh
source "$RIGZ_LIB/brew-trust.sh"

# gik opens a repo in GitKraken, SourceGit or lazygit (gik .; giki picks one with fzf).
platform_is_linux && ensure_brew_in_path
if command -v gik &>/dev/null; then
    hook_exit ok "gik is installed"
fi
# GIK_BREW_FORMULA overrides the Homebrew formula to install.
GIK_BREW_FORMULA="${GIK_BREW_FORMULA:-igorlino/tap/gik}"
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi
if command -v brew &>/dev/null; then
    # Homebrew 7 refuses a formula from an untrusted tap; trust only this one formula.
    brew_trust_formula "$GIK_BREW_FORMULA" || true
    brew install "$GIK_BREW_FORMULA" || true
fi
# brew can exit 0 without installing anything, so look for the program.
if command -v gik &>/dev/null; then
    echo "  ✅  Installed gik ($GIK_BREW_FORMULA)"
    hook_exit changed "installed gik"
fi
hook_exit failed "gik is not installed" "$(brew_install_hint "$GIK_BREW_FORMULA")"
