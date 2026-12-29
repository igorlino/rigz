#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path
# No cd to the repository root: -x resolves archive and output paths against the caller's directory.

show_usage() {
    cat <<'EOF_USAGE'
Usage: rigz tool sevenzip [OPTIONS]

Options:
  -i, --install          Install 7-Zip (7zz) via Homebrew if missing
  -c, --check            Check that 7zz is installed
  -x, --extract <file>   Extract a .7z/.zip (or other 7-Zip format) archive, prompting for a password when encrypted
  -o, --output <dir>     Extraction directory for -x (default: ./<archive name without extension>)
  --help, -h             Show this help message

Set RIGZ_7Z_PASSWORD to pass the password non-interactively. It then shows in the
process list while 7zz runs, so prefer the prompt on shared machines.

If no option is provided, 7-Zip is installed.
EOF_USAGE
}

# Homebrew's sevenzip formula ships 7zz; apt's 7zip ships 7zz too, older p7zip ships 7z.
find_7z() {
    local bin
    for bin in 7zz 7z; do
        if command -v "$bin" &>/dev/null; then
            command -v "$bin"
            return 0
        fi
    done
    return 1
}

check_sevenzip() {
    echo "==> Checking 7-Zip..."
    local bin
    if bin="$(find_7z)"; then
        printf "  ✅  %s installed: %s\n" "$(basename "$bin")" "$("$bin" 2>&1 | sed -n '/7-Zip/{p;q}' || true)"
    else
        echo "  ❌  7-Zip not installed — run: rigz tool sevenzip -i"
        return 1
    fi
}

install_sevenzip() {
    echo "==> Checking 7-Zip installation..."
    local bin
    if bin="$(find_7z)"; then
        printf "  ✅  7-Zip is already installed: %s\n" "$bin"
    elif command -v brew &>/dev/null; then
        echo "  → Installing sevenzip via Homebrew..."
        brew install sevenzip
        if bin="$(find_7z)"; then
            printf "  ✅  Installed 7-Zip: %s\n" "$bin"
        else
            echo "  ❌  brew install sevenzip finished but neither 7zz nor 7z is on PATH" >&2
            exit 1
        fi
    else
        echo "  ❌  Homebrew not found. Please install 7-Zip manually: https://www.7-zip.org" >&2
        exit 1
    fi
}

extract_archive() {
    local archive="$1" outdir="$2" bin name
    if [[ ! -f "$archive" ]]; then
        echo "  ❌  Archive not found: $archive" >&2
        exit 1
    fi
    if ! bin="$(find_7z)"; then
        echo "  ❌  7-Zip not installed — run: rigz tool sevenzip -i" >&2
        exit 1
    fi
    if [[ -z "$outdir" ]]; then
        name="$(basename "$archive")"
        outdir="${name%.*}"
        [[ "$outdir" == "$name" || -z "$outdir" ]] && outdir="$name.out"
    fi
    echo "==> Extracting $archive → $outdir/"
    local args=(x "$archive" "-o$outdir")
    # Without -p, 7zz prompts on the TTY only when the archive is encrypted.
    [[ -n "${RIGZ_7Z_PASSWORD:-}" ]] && args+=("-p${RIGZ_7Z_PASSWORD}")
    if [[ -z "${RIGZ_7Z_PASSWORD:-}" && ! -t 0 ]]; then
        # No TTY and no password: fail instead of hanging on a prompt.
        "$bin" "${args[@]}" </dev/null
    else
        "$bin" "${args[@]}"
    fi
    echo "  ✅  Extracted to $outdir/"
}

mode="install"
archive=""
outdir=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i) mode="install"; shift ;;
        --check|-c) mode="check"; shift ;;
        --extract|-x)
            [[ $# -ge 2 ]] || { echo "Missing archive for $1" >&2; show_usage >&2; exit 1; }
            mode="extract"; archive="$2"; shift 2
            ;;
        --output|-o)
            [[ $# -ge 2 ]] || { echo "Missing directory for $1" >&2; show_usage >&2; exit 1; }
            outdir="$2"; shift 2
            ;;
        --help|-h) show_usage; exit 0 ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

case "$mode" in
    install) install_sevenzip ;;
    check) check_sevenzip ;;
    extract) extract_archive "$archive" "$outdir" ;;
esac
