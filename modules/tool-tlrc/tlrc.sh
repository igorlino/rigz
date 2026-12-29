#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path
cd "$ROOT"

show_usage() {
    cat <<'EOF_USAGE'
Usage: rigz tool tlrc [OPTIONS]

Options:
  -i, --install    Install tlrc (the tldr client) via Homebrew if missing
  -u, --update     Download or refresh the tldr pages cache (tldr --update)
  -c, --check      Check that tlrc is installed and the pages cache is present
  --help, -h       Show this help message

If no option is provided, tlrc is installed and the pages cache is refreshed.
EOF_USAGE
}

check_tlrc() {
    local ok=1 cache_dir
    echo "==> Checking tlrc..."
    if command -v tldr &>/dev/null; then
        printf "  ✅  tldr installed: %s\n" "$(tldr --version 2>&1 | head -1)"
    else
        echo "  ❌  tlrc not installed — run: rigz tool tlrc -i"
        return 1
    fi
    cache_dir="$(platform_cache_home)/tlrc"
    if [[ -d "$cache_dir" ]] && [[ -n "$(ls -A "$cache_dir" 2>/dev/null)" ]]; then
        echo "  ✅  pages cache present: $cache_dir"
    else
        echo "  ⚠️   pages cache missing — run: rigz tool tlrc -u"
        ok=0
    fi
    [[ "$ok" -eq 1 ]]
}

install_tlrc() {
    echo "==> Checking tlrc installation..."
    if command -v tldr &>/dev/null; then
        printf "  ✅  tlrc is already installed: %s\n" "$(tldr --version 2>&1 | head -1)"
    elif command -v brew &>/dev/null; then
        echo "  → Installing tlrc via Homebrew..."
        brew install tlrc
        if command -v tldr &>/dev/null; then
            printf "  ✅  Installed tlrc: %s\n" "$(tldr --version 2>&1 | head -1)"
        else
            echo "  ❌  brew install tlrc finished but tldr is not on PATH" >&2
            exit 1
        fi
    else
        echo "  ❌  Homebrew not found. Please install tlrc manually: https://github.com/tldr-pages/tlrc" >&2
        exit 1
    fi
}

update_cache() {
    echo "==> Updating tldr pages cache..."
    if ! command -v tldr &>/dev/null; then
        echo "  ❌  tlrc not installed — run: rigz tool tlrc -i" >&2
        exit 1
    fi
    tldr --update
    echo "  ✅  tldr pages cache updated"
}

mode="all"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i) mode="install"; shift ;;
        --update|-u) mode="update"; shift ;;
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
    install) install_tlrc ;;
    update) update_cache ;;
    check) check_tlrc ;;
    all)
        install_tlrc
        echo
        update_cache
        ;;
esac
