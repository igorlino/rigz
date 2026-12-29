#!/usr/bin/env bash
# Tests for modules/tool-wsl/win-env.sh: Windows user environment variables set by rigz setup.
# A stub powershell.exe keeps the "Windows user environment" in a file, so the set / already
# set / kept / failed rules are checked without touching the real Windows environment.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
SCRIPT="$REPO_ROOT/modules/tool-wsl/win-env.sh"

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
mkdir -p "$stub"
store="$tmp/user-env"

# Stub powershell.exe: answers the two calls win-env.sh makes, with CRLF like the real one.
# STUB_READONLY=1 accepts a write and drops it (exit 0 without a change).
cat > "$stub/powershell.exe" <<'STUB'
#!/usr/bin/env bash
cmd="${*: -1}"
store="${STUB_STORE:?}"
touch "$store"
if [[ "$cmd" =~ SetEnvironmentVariable\(\'([^\']+)\',\'([^\']+)\',\'User\'\) ]]; then
    [[ "${STUB_READONLY:-0}" == "1" ]] && exit 0
    grep -v "^${BASH_REMATCH[1]}=" "$store" > "$store.tmp" || true
    printf '%s=%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" >> "$store.tmp"
    mv "$store.tmp" "$store"
elif [[ "$cmd" =~ GetEnvironmentVariable\(\'([^\']+)\',\'User\'\) ]]; then
    value="$(grep "^${BASH_REMATCH[1]}=" "$store" | cut -d= -f2- || true)"
    [[ -n "$value" ]] && printf '%s\r\n' "$value"
fi
exit 0
STUB
chmod +x "$stub/powershell.exe"

base_path="$stub:/usr/bin:/bin"
run() { STUB_STORE="$store" PATH="$base_path" bash "$SCRIPT"; }

echo "win-env: set"
out="$(run)"
assert_contains "sets a variable that has no value" "Set Windows user variable LIGHTCRAFT_GPU_BACKEND=vulkan" "$out"
assert_eq "the value is stored" "LIGHTCRAFT_GPU_BACKEND=vulkan" "$(cat "$store")"

echo "win-env: rerun"
out="$(run)"
assert_contains "reports a value that is already right" "✅  Windows user variable LIGHTCRAFT_GPU_BACKEND=vulkan" "$out"
assert_eq "a rerun writes nothing more" "1" "$(wc -l < "$store" | tr -d ' ')"

echo "win-env: a value of the user's own"
printf 'LIGHTCRAFT_GPU_BACKEND=dx12\n' > "$store"
rc=0
out="$(run)" || rc=$?
assert_contains "keeps another value and says so" "is 'dx12'; kept" "$out"
assert_eq "the user's value is untouched" "LIGHTCRAFT_GPU_BACKEND=dx12" "$(cat "$store")"
assert_eq "a kept value is not a failure" "0" "$rc"

echo "win-env: a write that does not stick"
: > "$store"
rc=0
out="$(STUB_READONLY=1 STUB_STORE="$store" PATH="$base_path" bash "$SCRIPT")" || rc=$?
assert_contains "reports the failed write" "Could not set Windows user variable LIGHTCRAFT_GPU_BACKEND=vulkan" "$out"
assert_eq "a failed write exits 1" "1" "$rc"

echo "win-env: outside WSL"
rc=0
out="$(STUB_STORE="$store" PATH="/usr/bin:/bin" bash "$SCRIPT")" || rc=$?
assert_eq "no-op without powershell.exe" "0" "$rc"
assert_eq "prints nothing without powershell.exe" "" "$out"

echo
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
