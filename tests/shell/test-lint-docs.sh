#!/usr/bin/env bash
# Tests for the Markdown lint (lib/lint/lint-docs.sh + .rumdl.toml).
# The integration cases use the real rumdl on purpose: if it is not installed they fail,
# so `just check` cannot silently skip the guard.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
LINT="$REPO_ROOT/lib/lint/lint-docs.sh"

passed=0
failed=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then (( ++passed )); printf "  ✔ %s\n" "$1"
    else (( ++failed )); printf "  ✖ %s\n    expected: %s\n    actual:   %s\n" "$1" "$2" "$3" >&2; fi
}
assert_contains() {
    if [[ "$3" == *"$2"* ]]; then (( ++passed )); printf "  ✔ %s\n" "$1"
    else (( ++failed )); printf "  ✖ %s\n    missing: %s\n    in:      %s\n" "$1" "$2" "$3" >&2; fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/docs" "$TMP_DIR/bin"

printf "markdown lint\n"

# Missing helper: a plain PATH without Homebrew must fail loudly, not skip.
rc=0; out="$(PATH=/usr/bin:/bin /bin/bash "$LINT" 2>&1)" || rc=$?
assert_eq "a missing rumdl is an error, not a skip" "1" "$rc"
assert_contains "and the message says how to install it" "brew install rumdl" "$out"

# Argument handling, with a stub that records what it was given.
cat > "$TMP_DIR/bin/rumdl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB_ARGS"
exit "${STUB_RC:-0}"
STUB
chmod +x "$TMP_DIR/bin/rumdl"
export STUB_ARGS="$TMP_DIR/args"
PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/docs/x.md" >/dev/null 2>&1 || true
assert_contains "it passes the repo config" "--config $REPO_ROOT/.rumdl.toml" "$(cat "$STUB_ARGS")"
assert_contains "it disables the cache so checks never write into the repo" "--no-cache" "$(cat "$STUB_ARGS")"
assert_contains "it fails on a config typo instead of ignoring it" "--deny-config-warnings" "$(cat "$STUB_ARGS")"
assert_contains "it checks the paths it was given" "$TMP_DIR/docs/x.md" "$(cat "$STUB_ARGS")"
rc=0; STUB_RC=1 PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/docs/x.md" >/dev/null 2>&1 || rc=$?
assert_eq "the checker's exit code is propagated" "1" "$rc"
PATH="$TMP_DIR/bin:$PATH" bash "$LINT" >/dev/null 2>&1 || true
assert_contains "with no arguments it lints the repo's Markdown" "README.md" "$(cat "$STUB_ARGS")"

# Integration with the real rumdl.
: > "$TMP_DIR/docs/ok.md"
printf '# Title\n\nSee [fine](./ok.md).\n\n- a list after a blank line\n' > "$TMP_DIR/docs/clean.md"
rc=0; bash "$LINT" "$TMP_DIR/docs/clean.md" >/dev/null 2>&1 || rc=$?
assert_eq "a clean file passes" "0" "$rc"

printf '# Title\n\nText.\n- a list right after text\n' > "$TMP_DIR/docs/style.md"
rc=0; out="$(bash "$LINT" "$TMP_DIR/docs/style.md" 2>&1)" || rc=$?
assert_eq "a style issue fails the lint" "1" "$rc"
assert_contains "and the report names the rule" "MD032" "$out"

printf '# Title\n\n%sword\n' "$(printf 'word %.0s' {1..80})" > "$TMP_DIR/docs/long.md"
rc=0; bash "$LINT" "$TMP_DIR/docs/long.md" >/dev/null 2>&1 || rc=$?
assert_eq "a long line passes: the line-length rule is off" "0" "$rc"

printf '# Title\n\nSee [gone](./nope/missing.md).\n' > "$TMP_DIR/docs/dead.md"
rc=0; out="$(bash "$LINT" "$TMP_DIR/docs/dead.md" 2>&1)" || rc=$?
assert_eq "a dead relative link fails the guard" "1" "$rc"
assert_contains "and the report names the rule and the link" "MD057" "$out"

printf '# Title\n\nSee [anchor](#not-there).\n' > "$TMP_DIR/docs/anchor.md"
rc=0; bash "$LINT" "$TMP_DIR/docs/anchor.md" >/dev/null 2>&1 || rc=$?
assert_eq "a broken anchor fails the guard" "1" "$rc"

rc=0; bash "$LINT" >/dev/null 2>&1 || rc=$?
assert_eq "the repo's own Markdown is clean" "0" "$rc"

printf "\n%d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
