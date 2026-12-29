#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-go/go.sh
# Verifies or installs the Go toolchain, GOPATH/GOBIN PATH configuration, and Go security/lint tools.

ROOT="$RIGZ_ROOT"
cd "$ROOT"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/pkg-credentials.sh
source "$RIGZ_LIB/pkg-credentials.sh"
ensure_brew_in_path

show_usage() {
    cat <<'EOF'
Usage: rigz tool go [OPTIONS]

Options:
  -c, --check      Verify Go installation, GOPATH/bin PATH setup, and Go tooling (default)
  -i, --install    Install Go and govulncheck via Homebrew and ensure GOPATH/bin is in ~/.zshrc
  -r, --registry   Write the registry and credential files for Go that a module of an overlay
                   brings (a private module host); without such a module there is nothing to write
  -n, --dry-run    With -r: print what would be written
  -h, --help       Show this help message

Without options, runs --check.
EOF
}

check_go() {
    local ok=1
    echo "==> Checking Go toolchain & environment..."

    if ! command -v go &>/dev/null; then
        echo "  ❌  go binary not found on PATH — run: rigz tool go -i"
        return 1
    fi

    printf "  ✅  go installed:           %s\n" "$(go version)"

    local gopath gobin target_bin
    gopath="$(go env GOPATH 2>/dev/null || echo "$HOME/go")"
    gobin="$(go env GOBIN 2>/dev/null || true)"
    target_bin="${gobin:-$gopath/bin}"

    if [[ ":$PATH:" == *":$target_bin:"* ]]; then
        printf "  ✅  Go bin directory:       %s (on PATH)\n" "${target_bin/#$HOME/\~}"
    else
        printf "  ⚠️   Go bin directory (%s) is not on PATH — run: rigz tool go -i\n" "${target_bin/#$HOME/\~}"
    fi

    if command -v govulncheck &>/dev/null; then
        printf "  ✅  govulncheck:            installed (%s)\n" "$(command -v govulncheck)"
    else
        echo "  ℹ️   govulncheck not installed (recommended: rigz tool go -i)"
    fi

    if [[ -f "$HOME/.netrc" ]]; then
        local perm
        perm="$(file_perm_octal "$HOME/.netrc")"
        if [[ "$perm" == "600" || "$perm" == "400" ]]; then
            printf "  ✅  ~/.netrc permissions:   0%s\n" "$perm"
        else
            printf "  ❌  ~/.netrc permissions:   0%s (expected 0600) — run: chmod 600 ~/.netrc\n" "$perm"
            ok=0
        fi
    fi

    # The files of a private registry, when a module brings them (pkg.credentials).
    if pkg_credentials_any go; then
        pkg_credentials_run check go || ok=0
    fi

    [[ "$ok" -eq 1 ]]
}

install_go() {
    echo "==> Installing Go & govulncheck via Homebrew..."
    if ! command -v brew &>/dev/null; then
        echo "❌ Error: Homebrew not found. Install Homebrew first: https://brew.sh/" >&2
        exit 1
    fi

    if command -v go &>/dev/null; then
        printf "  ✅  go already installed: %s\n" "$(go version)"
    else
        brew install go
        printf "  ✅  Installed go: %s\n" "$(go version)"
    fi

    if command -v govulncheck &>/dev/null; then
        printf "  ✅  govulncheck already installed\n"
    else
        brew install govulncheck
        printf "  ✅  Installed govulncheck\n"
    fi

    local zshrc="$HOME/.zshrc"
    local path_line='export PATH="$HOME/go/bin:$PATH"'
    if [[ -f "$zshrc" ]]; then
        if grep -qF 'go/bin' "$zshrc"; then
            echo "  ✅  ~/go/bin already present in ~/.zshrc"
        else
            printf '\n# Go binaries (managed by toolz)\n%s\n' "$path_line" >> "$zshrc"
            echo "  ✅  Added ~/go/bin to PATH in ~/.zshrc"
        fi
    fi
}

mode="check"
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            mode="check"
            shift
            ;;
        -i|--install)
            mode="install"
            shift
            ;;
        -r|--registry)
            mode="registry"
            shift
            ;;
        -n|--dry-run)
            export RIGZ_DRY_RUN=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

case "$mode" in
    check)
        check_go
        ;;
    install)
        install_go
        ;;
    registry)
        if ! pkg_credentials_any go; then
            echo "  ℹ️   No module brings registry or credential files for Go: nothing to write."
            exit 0
        fi
        echo "==> Writing the registry and credential files for Go..."
        pkg_credentials_run write go
        ;;
esac
