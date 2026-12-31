#!/usr/bin/env bash
# Tests for modules/tool-wsl/op-shim.sh: the WSL ~/.local/bin/op -> op.exe shim.
# A stub op.exe prints the WSLENV and OP_ACCOUNT it receives, so forwarding,
# CR stripping, exit codes and the install/refresh/skip rules are checked
# without the real 1Password CLI.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
INSTALLER="$REPO_ROOT/modules/tool-wsl/op-shim.sh"

passed=0
failed=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        passed=$((passed + 1))
        printf "  ✔ %s\n" "$desc"
    else
        failed=$((failed + 1))
        printf "  ✖ %s\n    expected: '%s'\n    actual:   '%s'\n" "$desc" "$expected" "$actual" >&2
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        passed=$((passed + 1))
        printf "  ✔ %s\n" "$desc"
    else
        failed=$((failed + 1))
        printf "  ✖ %s\n    expected to contain: '%s'\n    actual:              '%s'\n" "$desc" "$needle" "$haystack" >&2
    fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
stub="$tmp/stub"
bin="$tmp/bin"
mkdir -p "$stub" "$bin"

# Stub op.exe: CRLF output like the real Windows binary; exit code from STUB_RC.
cat > "$stub/op.exe" <<'STUB'
#!/usr/bin/env bash
printf 'WSLENV=%s\r\n' "${WSLENV:-}"
printf 'ARGS=%s\r\n' "$*"
exit "${STUB_RC:-0}"
STUB
chmod +x "$stub/op.exe"

# Keep the test PATH free of any real op so the installer is not skipped.
base_path="$stub:/usr/bin:/bin"

echo "op-shim: install"
out="$(PATH="$base_path" bash "$INSTALLER" --target "$bin/op")"
assert_contains "installs into an empty target" "Installed WSL 1Password CLI shim" "$out"
assert_eq "shim is executable" "yes" "$([[ -x "$bin/op" ]] && echo yes || echo no)"

echo "op-shim: runtime"
run="$(PATH="$bin:$base_path" WSLENV='WT_SESSION:WT_PROFILE_ID:' OP_ACCOUNT=my.example.com "$bin/op" read 'op://V/I/f')"
assert_contains "forwards OP_ACCOUNT via WSLENV" "WSLENV=WT_SESSION:WT_PROFILE_ID:OP_ACCOUNT" "$run"
assert_contains "passes arguments through" "ARGS=read op://V/I/f" "$run"
assert_eq "strips carriage returns" "0" "$(printf '%s' "$run" | tr -cd '\r' | wc -c | tr -d ' ')"

run="$(PATH="$bin:$base_path" WSLENV='OP_ACCOUNT/u' OP_ACCOUNT=x "$bin/op" whoami)"
assert_contains "does not duplicate an entry that already has flags" "WSLENV=OP_ACCOUNT/u" "$run"

run="$(PATH="$bin:$base_path" WSLENV='' OP_ACCOUNT=a OP_BIOMETRIC_UNLOCK_ENABLED=true "$bin/op" whoami)"
assert_contains "forwards every set OP_* variable" "WSLENV=OP_ACCOUNT:OP_BIOMETRIC_UNLOCK_ENABLED" "$run"

run="$(env -u OP_ACCOUNT PATH="$bin:$base_path" WSLENV='' "$bin/op" whoami)"
assert_contains "forwards nothing when no OP_* is set" "WSLENV=" "$run"
assert_eq "no OP_ACCOUNT entry when unset" "no" "$([[ "$run" == *OP_ACCOUNT* ]] && echo yes || echo no)"

rc=0
PATH="$bin:$base_path" STUB_RC=3 "$bin/op" whoami >/dev/null || rc=$?
assert_eq "propagates op.exe exit code" "3" "$rc"

echo "op-shim: refresh rules"
out="$(PATH="$base_path" bash "$INSTALLER" --target "$bin/op")"
assert_contains "reports a current shim" "is current" "$out"

printf '%s\n' '#!/usr/bin/env bash' 'set -o pipefail' 'op.exe "$@" | tr -d '"'"'\r'"'" > "$bin/op"
out="$(PATH="$base_path" bash "$INSTALLER" --target "$bin/op")"
assert_contains "upgrades the original one-line wtoolz shim" "Installed WSL 1Password CLI shim" "$out"
assert_contains "upgraded shim forwards WSLENV" "WSLENV" "$(cat "$bin/op")"

printf '#!/bin/sh\necho mine\n' > "$bin/op"
rc=0
out="$(PATH="$base_path" bash "$INSTALLER" --target "$bin/op" 2>&1)" || rc=$?
assert_eq "refuses to overwrite a foreign file" "1" "$rc"
assert_eq "foreign file is untouched" "echo mine" "$(sed -n 2p "$bin/op")"

rm -f "$bin/op"
other="$tmp/other"
mkdir -p "$other"
printf '#!/bin/sh\n' > "$other/op"
chmod +x "$other/op"
out="$(PATH="$other:$base_path" bash "$INSTALLER" --target "$bin/op")"
assert_contains "does not shadow a different op already on PATH" "not installing" "$out"
assert_eq "no shim written when another op exists" "no" "$([[ -e "$bin/op" ]] && echo yes || echo no)"

# RIGZ_PLATFORM_WSL=0: on a real WSL2 machine the op.exe of the host must not be found here.
rc=0
out="$(PATH="/usr/bin:/bin" RIGZ_PLATFORM_WSL=0 bash "$INSTALLER" --target "$bin/op")" || rc=$?
assert_eq "no-op outside WSL (no op.exe)" "0" "$rc"
assert_eq "nothing written outside WSL" "no" "$([[ -e "$bin/op" ]] && echo yes || echo no)"

echo "op-shim: op.exe that is not on PATH"
# winget installed the CLI a moment ago: its folder is on the PATH of Windows, and this session
# is older. The folder of the package holds op.exe; the user name has a space.
win="$tmp/win/Users/a user"
pkg="$win/AppData/Local/Microsoft/WinGet/Packages/AgileBits.1Password.CLI_Microsoft.Winget.Source_8wekyb3d8bbwe"
mkdir -p "$pkg"
cp "$stub/op.exe" "$pkg/op.exe"
late="$tmp/late"
mkdir -p "$late"
out="$(PATH="/usr/bin:/bin" RIGZ_PLATFORM_WSL=1 WIN_USER_HOME="$win" bash "$INSTALLER" --target "$late/op")"
assert_contains "installs the shim for an op.exe that is not on PATH" "Installed WSL 1Password CLI shim" "$out"
run="$(PATH="$late:/usr/bin:/bin" "$late/op" whoami)"
assert_contains "the shim starts the op.exe that is not on PATH" "ARGS=whoami" "$run"
out="$(PATH="/usr/bin:/bin" RIGZ_PLATFORM_WSL=1 WIN_USER_HOME="$win" bash "$INSTALLER" --target "$late/op")"
assert_contains "the shim of an op.exe that is not on PATH is current on the second run" "is current" "$out"
printf '#!/usr/bin/env bash\necho "ARGS=from-path %s"\n' '$*' > "$late/op.exe"
chmod +x "$late/op.exe"
run="$(PATH="$late:/usr/bin:/bin" "$late/op" whoami)"
assert_contains "the shim prefers the op.exe on PATH" "ARGS=from-path whoami" "$run"

echo "op-shim: the check of tool-op"
# The hook must not say "not installed" about a CLI that is on the Windows host.
# jq alone from its folder: an op of this machine can be beside it.
mkdir -p "$tmp/hook-home" "$tmp/tools"
ln -s "$(command -v jq)" "$tmp/tools/jq"
hook_out="$(PATH="/usr/bin:/bin:$tmp/tools" HOME="$tmp/hook-home" RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1 WIN_USER_HOME="$win" \
    bash "$REPO_ROOT/tests/shell/run-hook.sh" check tool-op 2>&1 || true)"
assert_contains "tool-op: an op.exe that is not on PATH is not called missing" "is installed on Windows" "$hook_out"
assert_eq "tool-op: no advice to install it" "no" "$([[ "$hook_out" == *"not installed"* || "$hook_out" == *"install via"* ]] && echo yes || echo no)"

echo
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
