#!/usr/bin/env bash
# Tests for the bash 5 requirement: lib/require-bash.sh, and the files that must still
# run on stock macOS /bin/bash 3.2 (lib/platform.sh).
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A bash that is older than 5, first on PATH. Stock macOS has one at /bin/bash; without it the
# old-bash cases cannot run, and that must fail the suite rather than skip it silently.
old_bash="${RIGZ_TEST_OLD_BASH:-/bin/bash}"
if ! "$old_bash" -c '[ "${BASH_VERSINFO[0]}" -lt 5 ]' 2>/dev/null; then
    # Only macOS ships an old bash. On another system (a sibling's machine that checks a port)
    # the suite says that it did not run; on macOS a missing old bash stays a failure.
    if ! platform_is_macos; then
        printf "  ⏭ bash guard tests (skipped, needs macOS: no bash 3.2/4.x here; set RIGZ_TEST_OLD_BASH to run them)\n"
        exit 0
    fi
    bad "0. an old bash for the guard tests" "$old_bash is missing or is bash 5+; set RIGZ_TEST_OLD_BASH to a bash 3.2/4.x"
    printf "bash guard tests: %d passed, %d failed\n" "$passed" "$failed"
    exit 1
fi
# And a bash 5 to re-run under: this shell when it is one, else Homebrew's.
new_bash="$BASH"
"$new_bash" -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]' 2>/dev/null || new_bash=/opt/homebrew/bin/bash
old_bin="$tmp/old-bin"
mkdir -p "$old_bin"
ln -s "$old_bash" "$old_bin/bash"

echo "require-bash.sh"
# 1. Every entry script asks for RIGZ_LIB and then sources the guard from it, right after
#    `set -euo pipefail`: no script computes a path from its own place. bootstrap.sh installs
#    bash and avoids bash 4+ syntax instead. tool/phone.sh sources modules/tool-phone/lib/phone-platform.sh
#    first, and that file sources the guard.
missing=()
for f in "$ROOT"/scripts/*/*.sh "$ROOT"/modules/*/*.sh; do
    [[ -f "$f" ]] || continue
    case "$f" in */bootstrap/bootstrap.sh|*/modules/tool-phone/phone.sh) continue ;; esac
    awk '$0 == "set -euo pipefail" { getline; asks = ($0 == ": \"${RIGZ_LIB:?run this command through rigz}\""); getline; getline
            found = (asks && $0 == "source \"$RIGZ_LIB/require-bash.sh\""); exit } END { exit !found }' "$f" \
        || missing+=("${f#"$ROOT"/}")
done
if [[ ${#missing[@]} -eq 0 ]]; then ok "1. every entry script asks for RIGZ_LIB and sources require-bash.sh from it, after set -euo pipefail"; else bad "1. guard missing" "${missing[*]}"; fi

# Fixture: a script laid out like scripts/<group>/x.sh that prints what it ran under.
mkdir -p "$tmp/repo/lib" "$tmp/repo/scripts/grp"
cp "$ROOT/lib/require-bash.sh" "$tmp/repo/lib/"
cat > "$tmp/repo/scripts/grp/x.sh" <<'FIXTURE'
#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
source "$RIGZ_LIB/require-bash.sh"
empty=()
echo "major=${BASH_VERSINFO[0]} reexec=${RIGZ_BASH_REEXEC:-} path_bash=$(command -v bash) n=$# empty=${#empty[@]} ${empty[@]} args=$*"
if [ "${NEST:-0}" = 1 ]; then NEST=0 bash "$0" nested; fi
FIXTURE

# 2. Under an old bash with a bash 5 available, the guard re-runs the script and keeps its
#    arguments and PATH (a changed PATH would hide "tool missing" cases). A nested `bash script`
#    that finds the old bash first re-runs too, instead of failing on the inherited marker.
out="$(NEST=1 PATH="$old_bin:$PATH" RIGZ_BASH_CANDIDATES="$new_bash" "$old_bash" "$tmp/repo/scripts/grp/x.sh" 'a b' c 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"major=5 reexec=$old_bash path_bash=$old_bin/bash n=2"* && "$out" == *"args=a b c"* \
      && "$out" == *"major=5 reexec=$old_bash path_bash=$old_bin/bash n=1"*"args=nested"* ]]; then
    ok "2. old bash re-runs under bash 5, keeping arguments and PATH; nested calls re-run too"
else
    bad "2. re-exec" "rc=$rc $out"
fi

# 3. Without any bash 5, it stops with the fix instead of failing later in unrelated ways.
out="$(RIGZ_BASH_CANDIDATES="$tmp/none" "$old_bash" "$tmp/repo/scripts/grp/x.sh" 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"toolz needs bash 5 or newer"* && "$out" == *"brew install bash"* && "$out" == *"bootstrap.sh"* ]]; then
    ok "3. no bash 5: exits 1 with the install hint"
else
    bad "3. no bash 5" "rc=$rc $out"
fi

# 4. Under bash 5 it is a no-op: no re-run marker.
out="$("$new_bash" "$tmp/repo/scripts/grp/x.sh" 2>&1)"
if [[ "$out" == *"major=5 reexec= "* ]]; then ok "4. bash 5: no re-run"; else bad "4. bash 5 no-op" "$out"; fi

# 5. The platform library is sourced by the bootstrap, so it loads and answers under the old bash.
out="$("$old_bash" -c 'source "$1/lib/platform.sh" && platform_os && platform_arch' _ "$ROOT" 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" =~ ^(macos|linux)$'\n'(amd64|arm64)$ ]]; then ok "5. platform.sh runs on the old bash"; else bad "5. platform.sh on old bash" "rc=$rc $out"; fi

# 6. A real command, under the old bash, runs through its entry script: the entry script parses
# on the old bash, the guard re-runs it, and it starts the part of the system. The macOS part
# has an empty-array code path that the old bash cannot run.
out="$(PATH="$old_bin:$PATH" RIGZ_BASH_CANDIDATES="$new_bash" RIGZ_PLATFORM_OS=macos "$old_bash" "$ROOT/modules/tool-vscode/vscode.sh" --help 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"Usage: rigz tool vscode"* ]]; then ok "6. vscode.sh runs from an old bash through the guard and its entry script"; else bad "6. real script" "rc=$rc $out"; fi

# 7. bootstrap.sh parses and dry-runs on the old bash, and never sources the guard.
if "$old_bash" -c 'source "$1/lib/platform.sh" && platform_is_macos' _ "$ROOT"; then
    out="$("$old_bash" "$ROOT/bootstrap/bootstrap.sh" -n </dev/null 2>&1)" && rc=0 || rc=$?
    if [[ "$rc" -eq 0 && "$out" == *"[5/5] rigz setup"* && "$out" == *"Steps left for you"* ]] && ! grep -q 'require-bash.sh"$' "$ROOT/bootstrap/bootstrap.sh"; then
        ok "7. bootstrap.sh -n runs on the old bash"
    else
        bad "7. bootstrap on old bash" "rc=$rc $out"
    fi
else
    printf "  ⏭ 7. bootstrap.sh -n runs on the old bash (skipped, needs macOS)\n"
fi

# 8. No script computes a path from its own place: BASH_SOURCE is in bootstrap.sh only, which
# runs before rigz is installed. Every other script takes RIGZ_ROOT and RIGZ_LIB from its caller,
# so a folder can move without a change in the scripts. The checks of the repository itself
# (scripts/*.sh) are not scripts of rigz.
own_place=""
for f in "$ROOT"/scripts/*/*.sh "$ROOT"/scripts/*/*/*.sh "$ROOT"/lib/*.sh "$ROOT"/lib/*/*.sh "$ROOT"/modules/*/*.sh "$ROOT"/modules/*/*/*.sh "$ROOT"/tests/shell/*.sh; do
    [[ -f "$f" ]] || continue
    [[ "$f" == */test-bash-guard.sh ]] && continue
    [[ "$f" == */bootstrap/bootstrap.sh ]] && continue
    hits="$(grep -n 'BASH_SOURCE' "$f" || true)"
    [[ -n "$hits" ]] && own_place+="    ${f#"$ROOT"/}: ${hits%%$'\n'*}"$'\n'
done
if [[ -z "$own_place" ]]; then ok "8. no script computes a path from its own place"; else bad "8. scripts that read BASH_SOURCE" "$own_place"; fi

# The case for the justfile guard comes back with the recipes: the generated justfiles of
# docs/design.md.

printf "bash guard tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
