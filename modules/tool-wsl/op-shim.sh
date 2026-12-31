#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# modules/tool-wsl/op-shim.sh — WSL2 only.
#
# Installs ~/.local/bin/op, a shim that runs the Windows 1Password CLI (op.exe).
# The Linux op cannot reach the 1Password desktop app on Windows (its CLI
# integration is local IPC), while op.exe talks to it directly, so biometric /
# Windows Hello approval works from WSL through the shim.
#
# Windows processes see a WSL environment variable only when it is listed in
# WSLENV, so the shim forwards the OP_* variables that are set (most often
# OP_ACCOUNT: without it, a machine signed in to several accounts fails with
# "multiple accounts found").
#
# The shim starts op.exe from PATH. It also holds the place where op.exe was when it was written:
# an installer changes the PATH of Windows, and a WSL session that started before it keeps the
# old one, so a CLI that rigz setup installed a moment ago is found there.
#
# Usage: op-shim.sh [--target <path>]   (default ~/.local/bin/op)
# Writes the shim when the target is missing, or when it is a shim wtoolz
# wrote earlier (marker line, or the original one-line version). Any other
# file is left alone and reported.
#
# Exit: 0 installed / already current / not WSL, 1 foreign file in the way.

MARKER="# wtoolz: WSL op.exe shim"
LEGACY_LINE='op.exe "$@" | tr -d '"'"'\r'"'"

target="$HOME/.local/bin/op"
if [[ "${1:-}" == "--target" && -n "${2:-}" ]]; then
    target="$2"
fi

if ! op_exe="$(find_op_exe)"; then
    exit 0
fi

shim_body() {
    cat <<'SHIM'
#!/usr/bin/env bash
# wtoolz: WSL op.exe shim
# Runs the Windows 1Password CLI so the Windows desktop app can approve.
# Windows processes see WSL env vars only when listed in WSLENV, so forward
# the OP_* variables that are set. Rewritten by `rigz setup`; do not edit.
set -o pipefail
for _v in OP_ACCOUNT OP_BIOMETRIC_UNLOCK_ENABLED OP_FORMAT OP_CACHE OP_DEBUG \
          OP_ISO_TIMESTAMPS OP_SERVICE_ACCOUNT_TOKEN OP_CONNECT_HOST OP_CONNECT_TOKEN; do
    [[ -n "${!_v:-}" ]] || continue
    case ":${WSLENV:-}:" in
        *":$_v:"* | *":$_v/"*) ;;
        *) WSLENV="${WSLENV:+${WSLENV%:}:}$_v" ;;
    esac
done
export WSLENV
SHIM
    # %q: the path holds the name of a Windows user, which can have a space or a quote.
    printf '# op.exe from PATH, or from where it was when this shim was written.\n_op_exe=%q\n' "$op_exe"
    cat <<'SHIM'
command -v op.exe >/dev/null 2>&1 && _op_exe=op.exe
"$_op_exe" "$@" | tr -d '\r'
SHIM
}

# A different op earlier on PATH (e.g. a native Linux CLI paired with the Linux
# 1Password app under WSLg) is a deliberate choice: do not shadow it.
existing="$(command -v op 2>/dev/null || true)"
if [[ ! -e "$target" && -n "$existing" ]]; then
    echo "  ℹ️   op already resolves to $existing; not installing the op.exe shim"
    exit 0
fi

if [[ -e "$target" ]]; then
    if grep -qF "$MARKER" "$target" 2>/dev/null; then
        if [[ "$(shim_body)" == "$(cat "$target")" ]]; then
            echo "  ✅  WSL 1Password CLI shim at $target is current (-> op.exe)"
            exit 0
        fi
    elif ! grep -qxF "$LEGACY_LINE" "$target" 2>/dev/null; then
        echo "  ⚠️   $target exists and was not written by wtoolz; leaving it alone" >&2
        exit 1
    fi
fi

mkdir -p "$(dirname "$target")"
shim_body > "$target"
chmod +x "$target"
echo "  ✅  Installed WSL 1Password CLI shim at $target (-> op.exe, forwards OP_* via WSLENV)"
