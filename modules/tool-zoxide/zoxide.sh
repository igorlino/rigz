#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
cd "$ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path

INIT_COMMENT="# zoxide smart directory jumper (managed by toolz)"
# shellcheck disable=SC2016
INIT_LINE='command -v zoxide &>/dev/null && eval "$(zoxide init zsh)"'
EXCLUDE_COMMENT="# zoxide excluded directories (managed by toolz)"
# shellcheck disable=SC2016
EXCLUDE_LINE='export _ZO_EXCLUDE_DIRS="$HOME:$HOME/.ssh/*:$HOME/.gnupg/*:$HOME/.config/op/*"'

show_usage() {
    cat <<'EOF_USAGE'
Usage: rigz tool zoxide [OPTIONS]

Options:
  -i, --install    Install zoxide and fzf (needed by zi) via Homebrew if missing
  -a, --aliases    Add the zoxide init hook (z, zi) and secret-dir exclusions to ~/.zshrc
  -c, --check      Check zoxide, the ~/.zshrc init hook, and the exclusions
  --help, -h       Show this help message

If no option is provided, both install and shell setup will run.
EOF_USAGE
}

check_zoxide() {
    local ok=1
    echo "==> Checking zoxide & shell hook..."
    if command -v zoxide &>/dev/null; then
        printf "  ✅  zoxide installed: %s\n" "$(zoxide --version 2>&1 | head -1)"
    else
        echo "  ❌  zoxide not installed — run: rigz tool zoxide -i"
        ok=0
    fi
    if command -v fzf &>/dev/null; then
        printf "  ✅  fzf installed (needed by zi): %s\n" "$(fzf --version 2>&1 | head -1)"
    else
        echo "  ❌  fzf not installed (zi fails without it) — run: rigz tool zoxide -i"
        ok=0
    fi
    if [[ -f "$HOME/.zshrc" ]] && grep -qF 'zoxide init zsh' "$HOME/.zshrc"; then
        echo "  ✅  ~/.zshrc runs zoxide init (z, zi)"
    else
        echo "  ⚠️   ~/.zshrc does not run zoxide init — run: rigz tool zoxide -a"
        ok=0
    fi
    if [[ -f "$HOME/.zshrc" ]] && grep -qF '_ZO_EXCLUDE_DIRS' "$HOME/.zshrc"; then
        echo "  ✅  ~/.zshrc excludes ~/.ssh, ~/.gnupg, ~/.config/op from the database"
    else
        echo "  ⚠️   _ZO_EXCLUDE_DIRS not set — run: rigz tool zoxide -a"
        ok=0
    fi
    [[ "$ok" -eq 1 ]]
}

install_zoxide() {
    echo "==> Checking zoxide installation..."
    if command -v zoxide &>/dev/null; then
        printf "  ✅  zoxide is already installed: %s\n" "$(zoxide --version 2>&1 | head -1)"
    elif command -v brew &>/dev/null; then
        echo "  → Installing zoxide via Homebrew..."
        brew install zoxide
        printf "  ✅  Installed zoxide: %s\n" "$(zoxide --version 2>&1 | head -1)"
    else
        echo "  ❌  Homebrew not found. Please install zoxide manually: https://github.com/ajeetdsouza/zoxide" >&2
        exit 1
    fi
    # zi (interactive jump) shells out to fzf
    if command -v fzf &>/dev/null; then
        printf "  ✅  fzf is already installed: %s\n" "$(fzf --version 2>&1 | head -1)"
    elif command -v brew &>/dev/null; then
        echo "  → Installing fzf via Homebrew (required by zi)..."
        brew install fzf
        printf "  ✅  Installed fzf: %s\n" "$(fzf --version 2>&1 | head -1)"
    else
        echo "  ❌  Homebrew not found. Please install fzf manually: https://github.com/junegunn/fzf" >&2
        exit 1
    fi
}

setup_shell() {
    echo "==> Configuring zoxide shell hook..."
    local zshrc="$HOME/.zshrc"
    touch "$zshrc"
    if grep -qF 'zoxide init zsh' "$zshrc"; then
        echo "  ✅  zoxide init already in ~/.zshrc"
    else
        printf '\n%s\n%s\n' "$INIT_COMMENT" "$INIT_LINE" >> "$zshrc"
        echo "  ✅  Added zoxide init (z, zi) to ~/.zshrc"
    fi
    if grep -qF '_ZO_EXCLUDE_DIRS' "$zshrc"; then
        echo "  ✅  _ZO_EXCLUDE_DIRS already set in ~/.zshrc"
    else
        printf '\n%s\n%s\n' "$EXCLUDE_COMMENT" "$EXCLUDE_LINE" >> "$zshrc"
        echo "  ✅  Excluded ~/.ssh, ~/.gnupg, ~/.config/op from the zoxide database"
    fi
}

mode="all"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i) mode="install"; shift ;;
        --aliases|-a) mode="aliases"; shift ;;
        --check|-c) mode="check"; shift ;;
        --help|-h) show_usage; exit 0 ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

case "$mode" in
    install) install_zoxide ;;
    aliases) setup_shell ;;
    check) check_zoxide ;;
    all)
        install_zoxide
        echo
        setup_shell
        ;;
esac
