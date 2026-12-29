#!/usr/bin/env bash
# Tests for `rigz tool rumdl` (modules/tool-rumdl/rumdl.sh): presets, config detection, paths,
# install verification. rumdl and brew are stubs, so nothing is installed or linted for real.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
TOOL="$REPO_ROOT/modules/tool-rumdl/rumdl.sh"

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
assert_not_contains() {
    if [[ "$3" != *"$2"* ]]; then (( ++passed )); printf "  ✔ %s\n" "$1"
    else (( ++failed )); printf "  ✖ %s\n    unexpected: %s\n    in:         %s\n" "$1" "$2" "$3" >&2; fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
STUBS="$TMP_DIR/stubs"; BARE="$TMP_DIR/bare"; mkdir -p "$STUBS" "$BARE"
ARGS="$TMP_DIR/args"; export STUB_ARGS="$ARGS"

# Stub rumdl: record the arguments, answer --version, exit with STUB_RC.
cat > "$STUBS/rumdl" <<'STUB'
#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && { echo "rumdl 9.9.9"; exit 0; }
printf '%s\n' "$*" > "$STUB_ARGS"
exit "${STUB_RC:-0}"
STUB
chmod +x "$STUBS/rumdl"
# A PATH without rumdl, but with the real tools the script needs.
for t in jq git dirname grep sed head; do ln -s "$(command -v "$t")" "$BARE/$t"; done
BARE_PATH="$BARE:/usr/bin:/bin"

run() { PATH="$STUBS:$PATH" bash "$TOOL" "$@" 2>/dev/null || true; cat "$ARGS" 2>/dev/null; rm -f "$ARGS"; }

# A git repo with tracked, new and ignored Markdown, and no rumdl config.
REPO="$TMP_DIR/repo"; mkdir -p "$REPO/docs" "$REPO/ignored"
git -C "$REPO" init -q
printf '# a\n' > "$REPO/README.md"; printf '# b\n' > "$REPO/docs/guide.md"
git -C "$REPO" add README.md; printf 'ignored/\n' > "$REPO/.gitignore"; printf '# x\n' > "$REPO/ignored/skip.md"

printf "rigz tool rumdl\n"

out="$(cd "$REPO" && run)"
assert_contains "with no config the links preset applies" "--no-config --enable MD011,MD042,MD051,MD052,MD053,MD057" "$out"
assert_contains "default paths include tracked Markdown" "README.md" "$out"
assert_contains "default paths include new, untracked Markdown" "docs/guide.md" "$out"
assert_not_contains "default paths skip ignored files" "skip.md" "$out"
assert_contains "the checker never writes a cache" "--no-cache" "$out"

assert_contains "--preset style disables only line length" "--no-config --disable MD013" "$(cd "$REPO" && run -p style)"
assert_contains "--preset all enables every rule" "--no-config --enable all" "$(cd "$REPO" && run --preset all)"
out="$(cd "$REPO" && run -p style README.md)"
assert_contains "explicit paths are used" "README.md" "$out"
assert_not_contains "and replace the default list" "guide.md" "$out"

assert_contains "--fix is forwarded" "--fix" "$(cd "$REPO" && run -p style -f)"
out="$(cd "$REPO" && run -p style -f -n)"
assert_contains "--diff is forwarded" "--diff" "$out"
assert_not_contains "and wins over --fix, so nothing is written" "--fix" "$out"
assert_contains "unknown flags go to rumdl" "--statistics" "$(cd "$REPO" && run --statistics)"

rc=0; (cd "$REPO" && PATH="$STUBS:$PATH" bash "$TOOL" -p nope >/dev/null 2>"$TMP_DIR/err") || rc=$?
assert_eq "an unknown preset exits 2" "2" "$rc"
assert_contains "and names the valid presets" "all, links, style" "$(cat "$TMP_DIR/err")"

printf '[global]\ndisable = []\n' > "$REPO/.rumdl.toml"
out="$(cd "$REPO" && run)"
assert_contains "a repo config is used when no preset is given" "--config $REPO/.rumdl.toml" "$out"
assert_not_contains "and no preset flags are added" "--enable" "$out"
out="$(cd "$REPO/docs" && run guide.md)"
assert_contains "the config is found from a subfolder" "--config $REPO/.rumdl.toml" "$out"
assert_contains "an explicit preset overrides the repo config" "--no-config" "$(cd "$REPO" && run -p links)"

rc=0; (cd "$REPO" && STUB_RC=1 PATH="$STUBS:$PATH" bash "$TOOL" >/dev/null 2>&1) || rc=$?
assert_eq "the linter's exit code is propagated" "1" "$rc"

NOGIT="$TMP_DIR/plain"; mkdir -p "$NOGIT"
assert_contains "outside a git repo it lints ." " ." "$(cd "$NOGIT" && run)"

printf "install and check\n"
rc=0; out="$(PATH="$BARE_PATH" bash "$TOOL" 2>&1)" || rc=$?
assert_eq "linting without rumdl is an error" "1" "$rc"
assert_contains "and the message says how to install it" "rigz tool rumdl -i" "$out"

printf '#!/usr/bin/env bash\necho "brew $*" >> "$STUB_BREW"\nexit 0\n' > "$STUBS/brew"; chmod +x "$STUBS/brew"
export STUB_BREW="$TMP_DIR/brew.log"; : > "$STUB_BREW"
# brew must be on PATH without rumdl, so it gets its own stub dir.
mkdir -p "$TMP_DIR/brewonly"; cp "$STUBS/brew" "$TMP_DIR/brewonly/brew"
rc=0; out="$(PATH="$TMP_DIR/brewonly:$BARE_PATH" bash "$TOOL" -i 2>&1)" || rc=$?
assert_eq "install fails when brew exits 0 but rumdl is still missing" "1" "$rc"
assert_contains "and says so" "still missing" "$out"
assert_contains "after calling brew install rumdl" "brew install rumdl" "$(cat "$STUB_BREW")"

: > "$STUB_BREW"
rc=0; out="$(PATH="$STUBS:$PATH" bash "$TOOL" -i 2>&1)" || rc=$?
assert_eq "install is a no-op when rumdl exists" "0" "$rc"
assert_eq "and brew is not called" "" "$(cat "$STUB_BREW")"

out="$(cd "$REPO" && PATH="$STUBS:$PATH" bash "$TOOL" -c 2>&1)"
assert_contains "--check shows the version" "rumdl 9.9.9" "$out"
assert_contains "--check shows the config found" "$REPO/.rumdl.toml" "$out"
rc=0; PATH="$BARE_PATH" bash "$TOOL" -c >/dev/null 2>&1 || rc=$?
assert_eq "--check fails when rumdl is missing" "1" "$rc"

printf "the repo lint keeps every rule of the links preset\n"
printf '# x\n' > "$TMP_DIR/probe.md"
enabled="$(rumdl check --config "$REPO_ROOT/.rumdl.toml" --no-cache --verbose "$TMP_DIR/probe.md" 2>&1 </dev/null | sed -n 's/^ *- \(MD[0-9]*\) .*/\1/p' | sort | tr '\n' ',')"
missing=""
for r in $(jq -r '.presets.links.enable[]' "$REPO_ROOT/modules/tool-rumdl/data/rumdl-presets.json"); do
    [[ ",$enabled" == *",$r,"* ]] || missing+="$r "
done
assert_eq ".rumdl.toml enables every links preset rule" "" "$missing"
ignored="$(grep -oE 'MD0(11|42|51|52|53|57)' <(sed -n '/^\[per-file-ignores\]/,/^\[/p' "$REPO_ROOT/.rumdl.toml" | grep -v '^#') || true)"
assert_eq "and no per-file ignore turns a links preset rule off" "" "$ignored"

printf "\n%d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
