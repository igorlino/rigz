#!/usr/bin/env bash
# sh-tests.sh: runs the shell tests, several at a time: tests/shell/test-*.sh and the tests
# folder of every module. Each test has its own temporary folders, so the order does not matter.
# The output of each test is kept whole and printed in the order of the names, with the seconds
# that the test took.
#
# Usage: sh-tests.sh [-q]
#   -q   for a test that passes, print only its skipped cases and its last line
# RIGZ_TEST_JOBS sets how many tests run at a time (default: the processors, 8 at most).
# Exit: 0 every test passed, 1 a test failed. Runs on bash 3.2.
set -euo pipefail

quiet=0
[[ "${1:-}" == "-q" ]] && quiet=1
cd "$(dirname "$0")/.."

# No test may find the Homebrew of the machine by itself: see ensure_brew_in_path.
export RIGZ_BREW_PLACES=

jobs="${RIGZ_TEST_JOBS:-}"
if [[ -z "$jobs" ]]; then
    jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
    [[ "$jobs" =~ ^[0-9]+$ && "$jobs" -ge 1 ]] || jobs=2
    [[ "$jobs" -gt 8 ]] && jobs=8
fi

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

tests=()
for t in tests/shell/test-*.sh modules/*/tests/test-*.sh; do
    [[ -f "$t" ]] && tests+=("$t")
done
if [[ ${#tests[@]} -eq 0 ]]; then
    echo "error: no shell test found below $PWD" >&2
    exit 1
fi

# One line per test: xargs starts a bash for each, which writes the output and the exit code.
# shellcheck disable=SC2016  # the single quotes are for the inner bash
printf '%s\n' "${tests[@]}" | LOGS="$logs" xargs -P "$jobs" -I '{}' bash -c '
    name="${1//\//__}"
    rc=0
    start=$SECONDS
    bash "$1" > "$LOGS/$name.out" 2>&1 || rc=$?
    echo "$rc" > "$LOGS/$name.rc"
    echo "$((SECONDS - start))" > "$LOGS/$name.secs"
' _ '{}' || true

failed=0
for t in "${tests[@]}"; do
    name="${t//\//__}"
    rc="$(cat "$logs/$name.rc" 2>/dev/null || echo "no result")"
    # The seconds say which test is slow on a machine, such as under WSL2.
    echo "== $t ($(cat "$logs/$name.secs" 2>/dev/null || echo "?")s)"
    if [[ "$rc" != "0" ]]; then
        cat "$logs/$name.out" 2>/dev/null || true
        echo "  ✖ $t ended with: $rc" >&2
        failed=$((failed + 1))
    elif [[ "$quiet" -eq 1 ]]; then
        grep -E '⏭' "$logs/$name.out" || true
        tail -1 "$logs/$name.out"
    else
        cat "$logs/$name.out"
    fi
done
if [[ "$failed" -gt 0 ]]; then
    echo "error: $failed of ${#tests[@]} shell tests failed" >&2
    exit 1
fi
echo "${#tests[@]} shell tests passed"
