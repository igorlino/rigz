#!/usr/bin/env bash
# The release: the formula that scripts/render-formula.sh prints, and the rules of the release
# workflow that a review must not lose (pinned actions, no token on a command line).
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sums="$tmp/rigz-1.2.3-checksums.txt"
: > "$sums"
n=0
for target in darwin-arm64 darwin-amd64 linux-arm64 linux-amd64; do
    n=$((n + 1))
    printf '%064d  rigz-1.2.3-%s.tar.gz\n' "$n" "$target" >> "$sums"
done
printf '%064d  bootstrap.sh\n' 9 >> "$sums"

formula="$(bash "$ROOT/scripts/render-formula.sh" 1.2.3 "$sums")"
if [[ "$formula" == *'version "1.2.3"'* && "$(grep -c 'sha256 "' <<<"$formula")" == 4 \
    && "$formula" == *"releases/download/v1.2.3/rigz-1.2.3-linux-amd64.tar.gz\""*"sha256 \"$(printf '%064d' 4)\""* \
    && "$formula" == *'depends_on "igorlino/tap/justz"'* && "$formula" == *'bin.install "rigz"'* ]]; then
    ok "1. the formula pins the sha256 of each of the four archives"
else
    bad "1. formula" "$formula"
fi
if command -v ruby >/dev/null 2>&1; then
    if ruby -c <<<"$formula" >/dev/null 2>&1; then ok "2. the formula is valid Ruby"; else bad "2. the formula is not valid Ruby" "$(ruby -c <<<"$formula" 2>&1 | head -n 3)"; fi
else
    ok "2. skipped, needs ruby"
fi

grep -v 'linux-arm64' "$sums" > "$tmp/short.txt"
out="$(bash "$ROOT/scripts/render-formula.sh" 1.2.3 "$tmp/short.txt" 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"no sha256 for rigz-1.2.3-linux-arm64.tar.gz"* && "$out" != *"class Rigz"* ]]; then
    ok "3. a release without one archive gives no formula"
else
    bad "3. missing archive" "rc=$rc $out"
fi
out="$(bash "$ROOT/scripts/render-formula.sh" 'v1;x' "$sums" 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 2 ]]; then ok "4. a word that is not a version is refused"; else bad "4. version" "rc=$rc $out"; fi

wf="$ROOT/.github/workflows/release.yml"
unpinned="$(grep -E '^[[:space:]]*-?[[:space:]]*uses:' "$wf" | grep -vE '@[0-9a-f]{40} # v[0-9]' || true)"
if [[ -z "$unpinned" ]]; then ok "5. every action of the release workflow is pinned to a commit"; else bad "5. an action is not pinned" "$unpinned"; fi
token_lines="$(grep -nE 'run:.*\$\{\{ *secrets\.|^[[:space:]]+[a-z].*\$\{\{ *secrets\.' "$wf" | grep -vE '^[0-9]+:[[:space:]]+[A-Z_]+: \$\{\{ secrets\.[A-Z_]+ \}\}$' || true)"
top_rights="$(grep -A1 '^permissions:' "$wf" || true)"
if [[ -z "$token_lines" && "$top_rights" == *"contents: read"* ]]; then
    ok "6. a secret reaches a step through its environment only, and the workflow starts with read rights"
else
    bad "6. secrets or permissions of the release workflow" "$token_lines"
fi

printf "release tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
