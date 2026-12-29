#!/usr/bin/env bash
# Tests for the idiom lint (lib/lint/lint-idioms.sh + lib/lint/shell-idioms.json).
# The forbidden calls are built from parts, so that this file passes the lint it tests.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
LINT="$REPO_ROOT/lib/lint/lint-idioms.sh"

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
mkdir -p "$TMP_DIR/src"

# One file with one line, checked with the repository's own patterns.
check_line() {
    printf '#!/usr/bin/env bash\n%s\n' "$1" > "$TMP_DIR/src/case.sh"
    rc=0; out="$(bash "$LINT" "$TMP_DIR/src/case.sh" 2>&1)" || rc=$?
}

printf "idiom lint\n"

P="paste"
# paste-stdin-operand: no operand after the options.
for line in \
    "x=\"\$(cmd | $P -sd' ')\"" \
    "x=\"\$($P -sd' ' <<<\"\$has\")\"" \
    "cmd | $P -sd," \
    "cmd | $P -s -d ',' | sort" \
    "cmd | $P -s" \
    "cmd | $P -sd\"|\"; echo done"; do
    check_line "$line"
    assert_eq "fails: $line" "1" "$rc"
done
assert_contains "the report names the lesson" "paste-stdin-operand" "$out"
assert_contains "and the file and line" "$TMP_DIR/src/case.sh:2" "$out"
assert_contains "and where the reason is" "rigz features -L" "$out"

for line in \
    "x=\"\$(cmd | $P -sd' ' -)\"" \
    "x=\"\$($P -sd' ' - <<<\"\$has\")\"" \
    "cmd | $P -sd, - | sort" \
    "x=\"\$(cmd | $P -sd: -)\"" \
    "x=\"\$(cmd | $P -sd'|' -)\"" \
    "$P -s file.txt" \
    "$P -sd, a.txt b.txt" \
    "$P a.txt b.txt" \
    "my_$P -s"; do
    check_line "$line"
    assert_eq "passes: $line" "0" "$rc"
done

check_line "  # example: cmd | $P -sd,"
assert_eq "a comment line is not checked" "0" "$rc"
check_line "cmd | $P -sd,  # idiom-ok: paste-stdin-operand (GNU only: runs in the container)"
assert_eq "an idiom-ok mark with the lesson id passes" "0" "$rc"
check_line "cmd | $P -sd,  # idiom-ok: some-other-lesson"
assert_eq "an idiom-ok mark for another lesson does not" "1" "$rc"

# no-sudo-in-scripts: a call of the program, not a text that names it.
S="sudo"
for line in \
    "$S apt-get update" \
    "    $S -n true 2>/dev/null || exit 3" \
    "if $S -v; then echo ok; fi" \
    "exec $S bash script.sh" \
    "rm -f /usr/local/bin/x 2>/dev/null || $S rm -f /usr/local/bin/x" \
    "out=\$($S cat /etc/shadow)" \
    "if ! $S -n true; then exit 3; fi"; do
    check_line "$line"
    assert_eq "fails: $line" "1" "$rc"
done
assert_contains "the report names the lesson of sudo" "no-sudo-in-scripts" "$out"
for line in \
    "run_elevated apt-get update" \
    "echo \"run: $S apt install acl\"" \
    "printf '$S %s\\n' \"\$*\"" \
    "command -v $S >/dev/null" \
    "g$S.exe winget upgrade" \
    "pseudo ls"; do
    check_line "$line"
    assert_eq "passes: $line" "0" "$rc"
done

# no-download-into-shell: a download that a shell or tar reads from the pipe.
C="curl"
for line in \
    "$C -fsSL https://example.com/install.sh | sh" \
    "$C -fsSL https://example.com/install.sh | bash -s -- -y" \
    "wget -qO- https://example.com/install.sh | sh" \
    "/bin/bash -c \"\$($C -fsSL https://example.com/install.sh)\"" \
    "if ! $C -fsSL \"\$url\" | tar -xz -C \"\$dir\"; then exit 1; fi"; do
    check_line "$line"
    assert_eq "fails: $line" "1" "$rc"
done
assert_contains "the report names the lesson of the download" "no-download-into-shell" "$out"
for line in \
    "file=\"\$(fetch_pinned rtk-install)\"" \
    "sh \"\$installer\"" \
    "json=\"\$($C -fsSL https://example.com/api | jq -r .name)\"" \
    "echo 'never: $C https://example.com/x | sh'  # a text" \
    "# $C -fsSL https://example.com/install.sh | sh"; do
    check_line "$line"
    assert_eq "passes: $line" "0" "$rc"
done

(cd "$TMP_DIR/src" && printf '#!/usr/bin/env bash\ncmd | %s -s\n' "$P" > rel.sh)
rc=0; out="$(cd "$TMP_DIR/src" && bash "$LINT" rel.sh 2>&1)" || rc=$?
assert_eq "a relative path is resolved against the caller's directory" "1" "$rc"

# The patterns file: every idiom needs a lesson that exists, a pattern and a message.
printf '#!/usr/bin/env bash\necho ok\n' > "$TMP_DIR/src/clean.sh"
run_with() {
    printf '%s\n' "$1" > "$TMP_DIR/idioms.json"
    rc=0; out="$(SHELL_IDIOMS_PATH="$TMP_DIR/idioms.json" bash "$LINT" "$TMP_DIR/src/clean.sh" 2>&1)" || rc=$?
}
run_with '{"idioms":[{"lesson":"no-such-lesson","pattern":"x","message":"m"}]}'
assert_eq "an idiom whose lesson does not exist is an error" "1" "$rc"
assert_contains "and the message names it" "no-such-lesson is not a lesson" "$out"
run_with '{"idioms":[{"lesson":"paste-stdin-operand","message":"m"}]}'
assert_eq "an idiom without a pattern is an error" "1" "$rc"
run_with '{"idioms":[{"lesson":"paste-stdin-operand","pattern":"x"}]}'
assert_eq "an idiom without a message is an error" "1" "$rc"
run_with '{"idioms":[{"lesson":"paste-stdin-operand","pattern":"a(b","message":"m"}]}'
assert_eq "a pattern that grep refuses is an error, not a pass" "1" "$rc"
assert_contains "and the message says so" "does not work with this grep" "$out"
run_with 'not json'
assert_eq "a patterns file that is not JSON is an error" "1" "$rc"
run_with '{"idioms":[{"lesson":"paste-stdin-operand","pattern":"echo ok","message":"no echo here"}]}'
assert_eq "a pattern from the file is applied" "1" "$rc"
assert_contains "with its message" "no echo here" "$out"

# Outside a git checkout the file list cannot be made: that is an error, not "nothing to check".
mkdir -p "$TMP_DIR/copy/lib/lint"
cp "$LINT" "$TMP_DIR/copy/lib/lint/"
cp "$REPO_ROOT/lib/require-bash.sh" "$TMP_DIR/copy/lib/"
cp "$REPO_ROOT/lib/lint/shell-idioms.json" "$REPO_ROOT/lib/lint/lessons.json" "$TMP_DIR/copy/lib/lint/"
rc=0; out="$(GIT_CEILING_DIRECTORIES="$TMP_DIR" RIGZ_ROOT="$TMP_DIR/copy" RIGZ_LIB="$TMP_DIR/copy/lib" bash "$TMP_DIR/copy/lib/lint/lint-idioms.sh" 2>&1)" || rc=$?
assert_eq "a failed git listing fails the lint" "1" "$rc"
assert_contains "and says so" "git could not list" "$out"

rc=0; out="$(bash "$LINT" 2>&1)" || rc=$?
assert_eq "the repo's own scripts are clean" "0" "$rc"

printf "\n%d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
