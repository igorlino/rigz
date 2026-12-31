#!/usr/bin/env bash
# Tests for the shell lint (lib/lint/lint-shell.sh + .shellcheckrc).
# The integration cases use the real shellcheck on purpose: if it is not installed they fail,
# so `just check` cannot silently skip the guard.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
LINT="$REPO_ROOT/lib/lint/lint-shell.sh"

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
mkdir -p "$TMP_DIR/src" "$TMP_DIR/bin"

printf "shell lint\n"

# Missing helper: a plain PATH without Homebrew must fail loudly, not skip.
# On a system that keeps shellcheck in /usr/bin (an Ubuntu image), the plain PATH is a folder of
# links to every program of /bin and /usr/bin but that one.
plain_path=/usr/bin:/bin
if [[ -x /usr/bin/shellcheck || -x /bin/shellcheck ]]; then
    plain_path="$TMP_DIR/plain-bin"
    mkdir -p "$plain_path"
    for f in /bin/* /usr/bin/*; do
        # /bin can be a link to /usr/bin, so a name comes twice; a folder (X11) is no program.
        [[ "${f##*/}" == shellcheck || -d "$f" ]] || ln -sfn "$f" "$plain_path/${f##*/}"
    done
fi
rc=0; out="$(PATH="$plain_path" /bin/bash "$LINT" 2>&1)" || rc=$?
assert_eq "a missing shellcheck is an error, not a skip" "1" "$rc"
assert_contains "and the message says how to install it" "brew install shellcheck" "$out"

# Argument handling, with a stub that records what it was given. The lint starts several
# checkers at a time, so the stub adds to the record, and each case empties it first.
cat > "$TMP_DIR/bin/shellcheck" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == --version ]]; then
    printf 'ShellCheck - shell script analysis tool\nversion: %s\n' "${STUB_VERSION-0.12.0}"
    exit 0
fi
printf '%s\n' "$@" >> "$STUB_ARGS"
exit "${STUB_RC:-0}"
STUB
chmod +x "$TMP_DIR/bin/shellcheck"
export STUB_ARGS="$TMP_DIR/args"
: > "$TMP_DIR/src/x.sh"
: > "$STUB_ARGS"
PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/src/x.sh" >/dev/null 2>&1 || true
args="$(cat "$STUB_ARGS")"
assert_contains "it passes the repo policy" "$REPO_ROOT/.shellcheckrc" "$args"
assert_contains "it reports every severity, style included" "--severity=style" "$args"
assert_contains "it checks the paths it was given" "$TMP_DIR/src/x.sh" "$args"
: > "$STUB_ARGS"
(cd "$TMP_DIR/src" && PATH="$TMP_DIR/bin:$PATH" bash "$LINT" x.sh >/dev/null 2>&1) || true
assert_contains "a relative path is resolved against the caller's directory" "$TMP_DIR/src/x.sh" "$(cat "$STUB_ARGS")"
rc=0; STUB_RC=1 PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/src/x.sh" >/dev/null 2>&1 || rc=$?
assert_eq "the checker's exit code is propagated" "1" "$rc"
: > "$STUB_ARGS"
PATH="$TMP_DIR/bin:$PATH" bash "$LINT" >/dev/null 2>&1 || true
args="$(cat "$STUB_ARGS")"
assert_contains "with no arguments it lints the repo's scripts" "lib/lint/lint-shell.sh" "$args"
assert_contains "and its tests" "tests/shell/test-lint-shell.sh" "$args"
assert_contains "and the shared library" "lib/common.sh" "$args"

# The version floor: an older ShellCheck lacks checks this repo relies on.
for v in 0.11.9 0.9.0; do
    : > "$STUB_ARGS"
    rc=0; out="$(STUB_VERSION="$v" PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/src/x.sh" 2>&1)" || rc=$?
    assert_eq "shellcheck $v is refused" "1" "$rc"
    assert_contains "and the message says to upgrade" "brew upgrade shellcheck" "$out"
    assert_eq "and nothing is checked with it" "" "$(cat "$STUB_ARGS")"
done
for v in 0.12.0 0.12.1 0.13.0 1.0.0; do
    rc=0; STUB_VERSION="$v" PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/src/x.sh" >/dev/null 2>&1 || rc=$?
    assert_eq "shellcheck $v is accepted" "0" "$rc"
done
rc=0; out="$(STUB_VERSION="" PATH="$TMP_DIR/bin:$PATH" bash "$LINT" "$TMP_DIR/src/x.sh" 2>&1)" || rc=$?
assert_eq "a version that cannot be read is an error" "1" "$rc"

# Outside a git checkout the file list cannot be made: that is an error, not "nothing to check".
mkdir -p "$TMP_DIR/copy/lib/lint" "$TMP_DIR/copy/scripts"
cp "$LINT" "$TMP_DIR/copy/lib/lint/"
cp "$REPO_ROOT/lib/require-bash.sh" "$TMP_DIR/copy/lib/"
printf '#!/usr/bin/env bash\necho $1\n' > "$TMP_DIR/copy/scripts/bad.sh"
rc=0; out="$(GIT_CEILING_DIRECTORIES="$TMP_DIR" RIGZ_ROOT="$TMP_DIR/copy" RIGZ_LIB="$TMP_DIR/copy/lib" bash "$TMP_DIR/copy/lib/lint/lint-shell.sh" 2>&1)" || rc=$?
assert_eq "a failed git listing fails the lint" "1" "$rc"
assert_contains "and says so" "git could not list" "$out"

# Integration with the real shellcheck.
printf '#!/usr/bin/env bash\nname="$1"\necho "$name"\n' > "$TMP_DIR/src/clean.sh"
rc=0; bash "$LINT" "$TMP_DIR/src/clean.sh" >/dev/null 2>&1 || rc=$?
assert_eq "a clean script passes" "0" "$rc"

printf '#!/usr/bin/env bash\nname="$1"\necho $name\n' > "$TMP_DIR/src/note.sh"
rc=0; out="$(bash "$LINT" "$TMP_DIR/src/note.sh" 2>&1)" || rc=$?
assert_eq "a note fails the lint, not only a warning" "1" "$rc"
assert_contains "and the report names the rule" "SC2086" "$out"

printf '#!/usr/bin/env bash\nset -o pipefail\nls | grep -q x\n' > "$TMP_DIR/src/race.sh"
rc=0; out="$(bash "$LINT" "$TMP_DIR/src/race.sh" 2>&1)" || rc=$?
assert_eq "grep -q on a pipe under pipefail fails the lint" "1" "$rc"
assert_contains "and the report names the rule" "SC2337" "$out"

printf '#!/usr/bin/env bash\necho '"'"'run: export PATH="$HOME/bin:$PATH"'"'"'\n' > "$TMP_DIR/src/hint.sh"
rc=0; bash "$LINT" "$TMP_DIR/src/hint.sh" >/dev/null 2>&1 || rc=$?
assert_eq "a literal \$VAR in single quotes passes: the policy turns SC2016 off" "0" "$rc"

rc=0; bash "$LINT" >/dev/null 2>&1 || rc=$?
assert_eq "the repo's own scripts are clean" "0" "$rc"

printf "\n%d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
