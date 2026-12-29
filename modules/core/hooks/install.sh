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
# What the check of this module asks for. The bootstrap installs them; a person who installed
# rigz alone gets them here.
installed=""
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] && command -v brew &>/dev/null; then
    for tool in just jq rumdl shellcheck git; do
        command -v "$tool" &>/dev/null && continue
        brew install "$tool" || true
        # brew can exit 0 without installing anything, so look for the program.
        if command -v "$tool" &>/dev/null; then
            installed+=" $tool"
        else
            hook_exit failed "$tool is not installed" "brew install $tool"
        fi
    done
fi
# justz gives the help with examples, and the command name of an overlay is a shim of it. Without
# it rigz still works, so a failure here is a line and not a fault.
JUSTZ_BREW_FORMULA="${JUSTZ_BREW_FORMULA:-igorlino/tap/justz}"
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] && command -v brew &>/dev/null && ! command -v justz &>/dev/null; then
    brew_trust_formula "$JUSTZ_BREW_FORMULA" || true
    brew install "$JUSTZ_BREW_FORMULA" || true
    if command -v justz &>/dev/null; then
        installed+=" justz"
    else
        echo "  ⚠️  justz is not installed: the help with examples and the command names of overlays need it ($(brew_install_hint "$JUSTZ_BREW_FORMULA"))"
    fi
fi
if command -v gik &>/dev/null; then
    [[ -n "$installed" ]] && hook_exit changed "installed$installed"
    hook_exit ok "gik and the tools that rigz needs are installed"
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
    hook_exit changed "installed gik$installed"
fi
hook_exit failed "gik is not installed" "$(brew_install_hint "$GIK_BREW_FORMULA")"
