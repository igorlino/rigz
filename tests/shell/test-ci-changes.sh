#!/usr/bin/env bash
# The rules of scripts/ci-changes.sh: which change lets the ci workflow leave a job out. A rule
# that is too wide leaves a job out for a change that can break it.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

# verdict <file>...: the two answers on one line.
verdict() {
    printf '%s\n' "$@" | bash "$ROOT/scripts/ci-changes.sh" --files 2>/dev/null | tr '\n' ' '
}
expect() {
    local name="$1" want="$2" got
    shift 2
    got="$(verdict "$@")"
    if [[ "$got" == "$want " ]]; then ok "$name"; else bad "$name" "want: $want, got: $got"; fi
}

expect "1. only documents: no job for code" "code=false product=false" README.md docs/design.md skills/rigz-cli/SKILL.md
expect "2. a test or a template: code, and no first run" "code=true product=false" docs/a.md tests/shell/test-x.sh templates/overlay/justfile
expect "3. a module among documents: every job" "code=true product=true" README.md modules/apps/apps.sh
expect "4. the Go code, the bootstrap and the Feature: every job" "code=true product=true" cmd/rigz/main.go
expect "4b. the bootstrap" "code=true product=true" bootstrap/bootstrap.ps1
expect "4c. the Feature" "code=true product=true" features/src/rigz/install.sh
expect "5. the workflow itself: every job" "code=true product=true" .github/workflows/ci.yml
expect "6. a file with .md in a folder name is code" "code=true product=false" tests/x.md.d/run.sh

# 7. Without a commit to compare with, and for a nightly run, every job runs.
none="$(EVENT=push BASE=0000000000000000000000000000000000000000 bash "$ROOT/scripts/ci-changes.sh" 2>/dev/null | tr '\n' ' ')"
night="$(EVENT=schedule BASE="" bash "$ROOT/scripts/ci-changes.sh" 2>/dev/null | tr '\n' ' ')"
empty="$(printf '' | bash "$ROOT/scripts/ci-changes.sh" --files 2>/dev/null | tr '\n' ' ')"
if [[ "$none" == "code=true product=true " && "$night" == "$none" && "$empty" == "$none" ]]; then
    ok "7. no base, a nightly run and an empty list run every job"
else
    bad "7. fallback" "none=$none night=$night empty=$empty"
fi

printf "ci-changes tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
