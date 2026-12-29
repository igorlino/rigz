#!/usr/bin/env bash
# lib/brew-trust.sh — trust one third-party Homebrew formula or cask before installing it.
#
# Homebrew 7 refuses to load a formula from a tap it does not trust:
#   Refusing to load formula igorlino/tap/gik from untrusted tap igorlino/tap.
# so `brew install owner/tap/name` fails until the formula is trusted. Trusting lets Homebrew run
# the tap's Ruby code, so only the named formula is trusted, never the whole tap (`--tap`).
# Sourced by setup.sh. Kept bash 3.2-safe like the rest of lib.

# brew_trust_formula <formula> [brew]: trust <formula> when it is owner/tap/name. A core formula
# (no tap) needs no trust. A Homebrew without `brew trust` loads every tap, so nothing is done.
# Already trusted is a success. Returns brew's exit status on a failed trust.
brew_trust_formula() {
    _brew_trust formula "$@"
}

# brew_trust_cask <cask> [brew]: the same for a cask (docker/tap/sbx is one). A cask is trusted
# with `--cask`; `--formula` does not cover it.
brew_trust_cask() {
    _brew_trust cask "$@"
}

_brew_trust() {
    local kind="$1" name="$2" brew="${3:-brew}"
    case "$name" in
        */*/*) ;;
        *) return 0 ;;
    esac
    "$brew" trust --help >/dev/null 2>&1 || return 0
    "$brew" trust "--$kind" "$name" >/dev/null
}

# brew_install_hint <formula>: the commands a user runs to install <formula> by hand.
brew_install_hint() {
    case "$1" in
        */*/*) printf 'brew trust --formula %s && brew install %s' "$1" "$1" ;;
        *) printf 'brew install %s' "$1" ;;
    esac
}
