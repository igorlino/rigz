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

MARKER="managed by toolz (\`tz tool lazygit\`)"
ALIAS_COMMENT="# lazygit alias (managed by toolz)"
ALIAS_LINE="command -v lazygit &>/dev/null && alias lg='lazygit'"

show_usage() {
    cat <<'EOF_USAGE'
Usage: rigz tool lazygit [OPTIONS]

Options:
  -i, --install    Install lazygit via Homebrew if missing
  -a, --aliases    Add the lg alias to ~/.zshrc and write the lazygit config (delta pager)
  -c, --check      Check lazygit, the lg alias, and the lazygit config
  --help, -h       Show this help message

If no option is provided, both install and alias/config setup will run.
An existing lazygit config without the toolz marker is never overwritten.
EOF_USAGE
}

lazygit_version() {
    lazygit --version 2>&1 | grep -o ' version=[^,]*' | head -1 | tr -d ' '
}

config_dir() {
    if command -v lazygit &>/dev/null; then
        lazygit -cd 2>/dev/null && return 0
    fi
    printf '%s/lazygit\n' "$(platform_config_home)"
}

check_lazygit() {
    local ok=1 cfg
    echo "==> Checking lazygit & shell alias..."
    if command -v lazygit &>/dev/null; then
        printf "  ✅  lazygit installed: %s\n" "$(lazygit_version)"
    else
        echo "  ❌  lazygit not installed — run: rigz tool lazygit -i"
        ok=0
    fi
    if [[ -f "$HOME/.zshrc" ]] && grep -qF "alias lg='lazygit'" "$HOME/.zshrc"; then
        echo "  ✅  ~/.zshrc defines the lg alias"
    else
        echo "  ⚠️   ~/.zshrc does not define the lg alias — run: rigz tool lazygit -a"
        ok=0
    fi
    cfg="$(config_dir)/config.yml"
    if [[ -f "$cfg" ]] && grep -qF "$MARKER" "$cfg"; then
        echo "  ✅  lazygit config present (delta pager, managed by toolz)"
    elif [[ -f "$cfg" ]]; then
        echo "  ℹ️   lazygit config is user-managed (left untouched)"
    else
        echo "  ⚠️   lazygit config missing — run: rigz tool lazygit -a"
        ok=0
    fi
    [[ "$ok" -eq 1 ]]
}

install_lazygit() {
    echo "==> Checking lazygit installation..."
    if command -v lazygit &>/dev/null; then
        printf "  ✅  lazygit is already installed: %s\n" "$(lazygit_version)"
    elif command -v brew &>/dev/null; then
        echo "  → Installing lazygit via Homebrew..."
        brew install lazygit
        printf "  ✅  Installed lazygit: %s\n" "$(lazygit_version)"
    else
        echo "  ❌  Homebrew not found. Please install lazygit manually: https://github.com/jesseduffield/lazygit" >&2
        exit 1
    fi
}

setup_aliases() {
    echo "==> Configuring lazygit alias and config..."
    local zshrc="$HOME/.zshrc" dir cfg
    touch "$zshrc"
    if grep -qF "alias lg='lazygit'" "$zshrc"; then
        echo "  ✅  lg alias already defined in ~/.zshrc"
    else
        printf '\n%s\n%s\n' "$ALIAS_COMMENT" "$ALIAS_LINE" >> "$zshrc"
        echo "  ✅  Added lg alias to ~/.zshrc"
    fi

    dir="$(config_dir)"
    cfg="$dir/config.yml"
    if [[ -f "$cfg" ]] && ! grep -qF "$MARKER" "$cfg"; then
        echo "  ℹ️   $cfg is user-managed; left untouched"
        return 0
    fi
    mkdir -p "$dir"
    cat > "$cfg" <<EOF_CFG
# lazygit configuration — $MARKER
# Remove the word "managed" above to stop 'rigz tool lazygit -a' from rewriting this file.
gui:
  nerdFontsVersion: "3"
git:
  pagers:
    - pager: delta --dark --paging=never
EOF_CFG
    printf "  ✅  Wrote %s\n" "$cfg"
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
    install) install_lazygit ;;
    aliases) setup_aliases ;;
    check) check_lazygit ;;
    all)
        install_lazygit
        echo
        setup_aliases
        ;;
esac
