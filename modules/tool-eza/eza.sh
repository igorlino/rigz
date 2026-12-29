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

show_usage() {
    cat <<'EOF'
Usage: rigz tool eza [OPTIONS]

Options:
  -i, --install    Install eza via Homebrew if missing and configure aliases
  -a, --aliases    Generate ~/.config/eza/aliases.zsh and link to ~/.zshrc
  -c, --check      Check whether eza and ~/.config/eza/aliases.zsh are installed
  --help, -h       Show this help message

If no option is provided, both install and aliases setup will run.
EOF
}

check_eza() {
    local ok=1
    echo "==> Checking eza & shell aliases..."
    if command -v eza &>/dev/null; then
        printf "  ✅  eza installed: %s\n" "$(eza --version 2>&1 | head -1)"
    else
        echo "  ❌  eza not installed — run: rigz tool eza -i"
        ok=0
    fi
    if [[ -f "$HOME/.config/eza/aliases.zsh" ]]; then
        echo "  ✅  ~/.config/eza/aliases.zsh present"
    else
        echo "  ⚠️   ~/.config/eza/aliases.zsh missing — run: rigz tool eza -a"
        ok=0
    fi
    if [[ -f "$HOME/.zshrc" ]] && grep -qF '.config/eza/aliases.zsh' "$HOME/.zshrc"; then
        echo "  ✅  ~/.zshrc sources ~/.config/eza/aliases.zsh"
    else
        echo "  ⚠️   ~/.zshrc does not source ~/.config/eza/aliases.zsh — run: rigz tool eza -a"
        ok=0
    fi
    [[ "$ok" -eq 1 ]]
}

install_eza() {
    echo "==> Checking eza installation..."
    if command -v eza &>/dev/null; then
        printf "  ✅  eza is already installed: %s\n" "$(eza --version 2>&1 | head -1)"
    else
        if command -v brew &>/dev/null; then
            echo "  → Installing eza via Homebrew..."
            brew install eza
            printf "  ✅  Installed eza: %s\n" "$(eza --version 2>&1 | head -1)"
        else
            echo "  ❌  Homebrew not found. Please install eza manually: https://github.com/eza-community/eza" >&2
            exit 1
        fi
    fi
}

setup_aliases() {
    echo "==> Configuring eza aliases..."
    local config_dir="$HOME/.config/eza"
    local aliases_file="$config_dir/aliases.zsh"
    local zshrc="$HOME/.zshrc"

    mkdir -p "$config_dir"

    cat <<'EOF' > "$aliases_file"
# eza aliases — managed by `tz tool eza`
# Sourced from ~/.zshrc

if command -v eza &>/dev/null; then
    alias ls='eza'
    alias l='eza -lF --git'
    alias lS='eza -1'
    alias la='eza -lbhHiUmuSa --time-style=long-iso --git --color-scale'
    alias lam='la --sort=modified'
    alias ll='eza -lbF --git'
    alias llm='ll --sort=modified'
    alias lt='eza --tree --level=2'
    alias lsa='eza'
    command -v exa &>/dev/null || alias exa='eza'
fi
EOF
    printf "  ✅  Generated %s\n" "$aliases_file"

    local source_line='[[ -f "$HOME/.config/eza/aliases.zsh" ]] && source "$HOME/.config/eza/aliases.zsh"'

    if [[ -f "$zshrc" ]]; then
        if grep -qF '.config/eza/aliases.zsh' "$zshrc"; then
            echo "  ✅  Aliases already sourced in ~/.zshrc"
        else
            printf '\n# eza aliases (managed by toolz)\n%s\n' "$source_line" >> "$zshrc"
            echo "  ✅  Added source line to ~/.zshrc"
        fi
    else
        printf '# eza aliases (managed by toolz)\n%s\n' "$source_line" > "$zshrc"
        echo "  ✅  Created ~/.zshrc with eza aliases source line"
    fi
}

mode="all"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i)
            mode="install"
            shift
            ;;
        --aliases|-a)
            mode="aliases"
            shift
            ;;
        --check|-c)
            mode="check"
            shift
            ;;
        --help|-h)
            show_usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

case "$mode" in
    install)
        install_eza
        ;;
    aliases)
        setup_aliases
        ;;
    check)
        check_eza
        ;;
    all)
        install_eza
        echo
        setup_aliases
        ;;
esac
