#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-wsl/win-env.sh — WSL2 only.
#
# Sets Windows user environment variables that fix a Windows desktop app on this
# workstation. A Windows program started from the Start menu does not read
# ~/.zshrc, so such a setting has to live in the Windows user environment
# (HKCU\Environment), which is what this script writes.
#
# A variable is written only when it has no value yet. A value the user set to
# something else is a deliberate choice: it is kept and reported. The write is
# read back, because a PowerShell call can exit 0 without changing anything.
#
# Usage: win-env.sh
# Exit: 0 set / already set / kept / no powershell.exe, 1 a write did not stick.

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# NAME=value, one per entry. Names and values are plain tokens (letters, digits, _ . -),
# so they need no quoting inside the PowerShell snippet; anything else is refused.
WIN_ENV_VARS=(
    # LightCraft starts on DX12, which runs out of memory on the first frame on a 2 GB
    # card and leaves a blank white window (storytold/lightcraft#6901). Vulkan starts clean.
    "LIGHTCRAFT_GPU_BACKEND=vulkan"
)

if ! command -v powershell.exe &>/dev/null; then
    exit 0
fi

win_env_get() {
    run_pwsh "[Environment]::GetEnvironmentVariable('$1','User')"
}

failed=0
for entry in "${WIN_ENV_VARS[@]}"; do
    name="${entry%%=*}"
    value="${entry#*=}"
    if [[ ! "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ || ! "$value" =~ ^[A-Za-z0-9_.-]+$ ]]; then
        echo "  ❌  Windows user variable '$entry' is not a plain NAME=value; not set"
        failed=1
        continue
    fi

    current="$(win_env_get "$name" || true)"
    if [[ "$current" == "$value" ]]; then
        echo "  ✅  Windows user variable $name=$value"
        continue
    fi
    if [[ -n "$current" ]]; then
        echo "  ℹ️   Windows user variable $name is '$current'; kept (setup would set '$value')"
        continue
    fi

    run_pwsh "[Environment]::SetEnvironmentVariable('$name','$value','User')" >/dev/null || true
    if [[ "$(win_env_get "$name" || true)" == "$value" ]]; then
        echo "  ✅  Set Windows user variable $name=$value (programs started from now on see it)"
    else
        echo "  ❌  Could not set Windows user variable $name=$value"
        failed=1
    fi
done

exit "$failed"
