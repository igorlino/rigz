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
Usage: rigz tool curl [OPTIONS]

Options:
  -i, --install    Install curl via Homebrew if missing (keg-only: does not replace /usr/bin/curl)
  -p, --path       Put Homebrew curl first on PATH in ~/.zshrc (opt-in; changes the default curl)
  -c, --check      Check Homebrew curl, its CA bundle, and which curl runs first on PATH
  --help, -h       Show this help message

If no option is provided, --check runs.
EOF
}

# Homebrew curl is keg-only: it lives in $(brew --prefix curl)/bin and is not
# linked, so /usr/bin/curl (Apple, updated only with macOS) stays the default.
brew_curl_bin() {
    local prefix
    prefix="$(brew --prefix curl 2>/dev/null)" || return 1
    [[ -x "$prefix/bin/curl" ]] && printf '%s\n' "$prefix/bin/curl"
}

check_curl() {
    local ok=1 bin first
    echo "==> Checking curl..."
    if ! command -v brew &>/dev/null; then
        echo "  ❌  Homebrew not found. Install Homebrew first: https://brew.sh"
        return 1
    fi
    if bin="$(brew_curl_bin)" && [[ -n "$bin" ]]; then
        printf "  ✅  Homebrew curl: %s\n" "$("$bin" --version | head -1)"
        printf "  ✅  Homebrew curl formula: %s\n" "$(brew list --versions curl | awk '{print $2}')"
    else
        echo "  ❌  Homebrew curl not installed — run: rigz tool curl -i"
        ok=0
    fi
    first="$(command -v curl || true)"
    printf "  ℹ️   curl first on PATH: %s\n" "${first:-none}"
    local zshrc="$HOME/.zshrc" marker="# curl PATH (managed by toolz)"
    if [[ -f "$zshrc" ]] && grep -qF "$marker" "$zshrc"; then
        echo "  ✅  ~/.zshrc sets Homebrew curl first on PATH"
        if [[ -n "${bin:-}" && "$first" != "$(brew --prefix curl)/bin/curl" ]]; then
            echo "  ⚠️   ~/.zshrc sets it, but this shell still runs $first — open a new shell or run: source ~/.zshrc"
            ok=0
        fi
    else
        echo "  ℹ️   ~/.zshrc does not set Homebrew curl first on PATH (opt-in: rigz tool curl -p)"
    fi
    if platform_is_macos && [[ -e "$(brew --prefix)/bin/curl" ]]; then
        echo "  ⚠️   $(brew --prefix)/bin/curl exists — Homebrew curl is linked and overrides Apple curl on PATH"
    fi
    [[ "$ok" -eq 1 ]]
}

install_curl() {
    echo "==> Installing curl via Homebrew..."
    if ! command -v brew &>/dev/null; then
        echo "  ❌  Homebrew not found. Install Homebrew first: https://brew.sh" >&2
        exit 1
    fi
    if bin="$(brew_curl_bin)" && [[ -n "$bin" ]]; then
        printf "  ✅  Homebrew curl is already installed: %s\n" "$("$bin" --version | head -1)"
    else
        brew install curl
        bin="$(brew_curl_bin)"
        printf "  ✅  Installed Homebrew curl: %s\n" "$("$bin" --version | head -1)"
    fi
    echo "  ℹ️   Run it with: $(brew --prefix curl)/bin/curl"
    echo "  ℹ️   Apple's /usr/bin/curl stays the default; keg-only formulas are not linked."
}

# set_path : add Homebrew curl to the front of PATH in ~/.zshrc (idempotent).
# Opt-in: it changes which curl runs in every new shell, including the
# scripts in this repo that call `curl` by name.
set_path() {
    local zshrc="$HOME/.zshrc" marker="# curl PATH (managed by toolz)"
    local curl_prefix path_line
    echo "==> Putting Homebrew curl first on PATH..."
    if [[ -z "$(brew_curl_bin)" ]]; then
        echo "  ❌  Homebrew curl not installed — run: rigz tool curl -i" >&2
        exit 1
    fi
    # After the check above: without brew this assignment would stop the script under set -e,
    # before the message that says what to run.
    curl_prefix="$(brew --prefix curl)"
    path_line='export PATH="'"$curl_prefix"'/bin:$PATH"'
    if [[ -f "$zshrc" ]] && grep -qF "$marker" "$zshrc"; then
        echo "  ✅  ~/.zshrc already sets Homebrew curl on PATH"
    else
        printf '\n%s\n%s\n' "$marker" "$path_line" >> "$zshrc"
        echo "  ✅  Added to ~/.zshrc: $path_line"
        echo "  ℹ️   Open a new shell, or run: source ~/.zshrc"
    fi
}

mode="check"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i)
            mode="install"
            shift
            ;;
        --path|-p)
            mode="path"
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
        install_curl
        ;;
    path)
        set_path
        ;;
    check)
        check_curl
        ;;
esac
