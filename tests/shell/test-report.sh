#!/usr/bin/env bash
# Unit tests for the step and summary libraries of long runs (rigz update): lib/report.sh,
# and lib/pkgdiff.sh. Portable like them: stock macOS bash 3.2, BSD tools.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
stub_bin="$tmp_dir/bin"
mkdir -p "$stub_bin"

# Runs bash snippet $1 with the libraries sourced; prints its output and its exit code last.
with_libs() {
    bash -c 'set -euo pipefail
        source "$1/lib/engine.sh"; source "$1/lib/report.sh"; source "$1/lib/pkgdiff.sh"
        trap "report_cleanup" EXIT
        eval "$2"' _ "$ROOT" "$1" 2>&1 && echo "rc=0" || echo "rc=$?"
}

# 1. A failed step is recorded with its section's re-run hint and the run continues; the summary
#    lists every group and returns 1.
out="$(with_libs '
    report_section "rigz update apps"
    try_step "step one" false
    report_section "rigz update tool-wsl"
    note_failure "custom" "rigz tool x"
    note_upgraded "pkg 1.0 -> 2.0"
    note_action "bump pin"
    note_skipped "apt: no sudo"
    report_summary "Update"')"
if [[ "$out" == *"step one failed (exit 1); continuing."* \
    && "$out" == *"Upgraded (1):"*"pkg 1.0 -> 2.0"*"Needs review (1):"*"bump pin"*"Skipped (1):"*"apt: no sudo"* \
    && "$out" == *"Failed (2):"*"step one (re-run: rigz update apps)"*"custom (re-run: rigz tool x)"* \
    && "$out" == *"Update finished with 2 failed step(s)."* && "$out" == *"rc=1" ]]; then
    ok "1. try_step records a failure with the section's re-run hint, and report_summary lists every group and returns 1"
else
    bad "1. failure and summary" "$out"
fi

# 2. A run without changes says so and returns 0.
out="$(with_libs 'try_step "fine" true; report_summary "Update"')"
if [[ "$out" == *"Nothing changed."* && "$out" == *"✅ Update complete!"* && "$out" == *"rc=0" ]]; then
    ok "2. report_summary says when nothing changed and returns 0"
else
    bad "2. empty summary" "$out"
fi

# 3. run_compact prints only warnings under their heading, then one line with the pass count.
out="$(with_libs '
    fake() { printf "==> Section A\n  ✅  a\n  ✅  b\n==> Section B\n  ✅  c\n  ⚠️  d needs a fix\n"; }
    run_compact "Checks" "rigz doctor -A" fake')"
if [[ "$out" == *"==> Section B"*"⚠️  d needs a fix"*"Checks: 3 ok, see the lines above (details: rigz doctor -A)"* \
    && "$out" != *"Section A"* && "$out" != *"✅  a"* ]]; then
    ok "3. run_compact prints warnings under their heading, then one line with the pass count"
else
    bad "3. run_compact" "$out"
fi

# 4. try_step_notes adds each "⬆️" line to the actions; report_drop_failures removes by label prefix;
#    run_quiet shows the output only on failure; report_tmpfile files are removed at exit.
out="$(with_libs '
    bump() { printf "  ✅  A 1.0\n  ⬆️   B   1.0 -> 2.0 available (review and bump: rigz x)\n"; }
    try_step_notes "pins" bump >/dev/null
    try_step "winget upgrade" false >/dev/null
    report_drop_failures "winget upgrade"
    run_quiet sh -c "echo hidden" ; run_quiet sh -c "echo shown; exit 4" || echo "quiet rc=$?"
    report_tmpfile; echo "tmp=$REPORT_TMPFILE"
    report_summary "Update"')"
tmp_file="$(sed -n 's/^tmp=//p' <<<"$out")"
if [[ "$out" == *"Needs review (1):"*"B 1.0 -> 2.0 available (review and bump: rigz x)"* && "$out" != *"Failed"* \
    && "$out" != *"hidden"* && "$out" == *"      shown"*"quiet rc=4"* && -n "$tmp_file" && ! -e "$tmp_file" ]]; then
    ok "4. try_step_notes collects bumps, report_drop_failures drops by prefix, run_quiet shows output on failure, temp files go"
else
    bad "4. notes, drop, quiet, tmpfile" "$out"
fi

# 5. report_hook_result ends a hook with what the run recorded: failed before needs-person before
#    changed before ok, and each entry as a line of the summary.
res() { env -u RIGZ_RESULT bash -c 'set -euo pipefail
        source "$1/lib/engine.sh"; source "$1/lib/report.sh"
        report_section "rigz update x"; eval "$2"; report_hook_result "all current"' _ "$ROOT" "$1" 2>&1 && echo "rc=0" || echo "rc=$?"; }
res_ok="$(res ':')"
res_changed="$(res 'note_upgraded "jq 1.7 -> 1.8"; note_action "look at this"')"
res_person="$(res 'note_upgraded "jq 1.7 -> 1.8"; note_skipped "apt: nobody typed the password"')"
res_failed="$(res 'note_skipped "apt"; try_step "brew upgrade" false')"
if [[ "$res_ok" == "ok: all current"$'\n'"rc=0" ]] \
    && [[ "$res_changed" == "changed: 1 upgraded"$'\n'"  - upgraded: jq 1.7 -> 1.8"$'\n'"  - review: look at this"$'\n'"rc=0" ]] \
    && [[ "$res_person" == *"needs-person: 1 step(s) wait for a person (fix: rigz update x)"*"  - skipped: apt: nobody typed the password"*"rc=3" ]] \
    && [[ "$res_failed" == *"failed: 1 step(s) failed (fix: rigz update x)"*"  - failed: brew upgrade (re-run: rigz update x)"*"rc=1" ]]; then
    ok "5. report_hook_result turns the record of a run into the result of a hook"
else
    bad "5. report_hook_result" "$res_ok / $res_changed / $res_person / $res_failed"
fi

# 6. pkgdiff: version changes and removals between two snapshots go to the summary.
out="$(with_libs '
    note_brew_upgrades "$(printf "gik 0.1.1\nuv 0.13\nsame 1\n")" "$(printf "gik 0.1.2\nuv 0.14\nsame 1\n")"
    note_npm_changes "$(printf "a 1\nb 2\n")" "$(printf "a 1.1\n")" >/dev/null
    note_npm_changes "" "$(printf "a 1\n")"
    report_summary "Update"')"
if [[ "$out" == *"Upgraded (4):"* && "$out" == *"gik                      0.1.1 -> 0.1.2"* && "$out" == *"uv                       0.13 -> 0.14"* \
    && "$out" == *"npm/a                    1 -> 1.1"* && "$out" == *"npm/b                    2 removed"* && "$out" != *"same"* ]]; then
    ok "6. pkgdiff records upgraded and removed packages, and skips an empty snapshot"
else
    bad "6. pkgdiff" "$out"
fi

# 7. A package that brew cannot list makes it exit 1: the snapshot keeps the others, and the caller goes on.
cat >"$stub_bin/brew" <<'STUB'
#!/bin/sh
case "$*" in
    "list --formula --versions") echo "jq 1.7 1.8" ;;
    "list --cask --versions") echo "good-app 2.0"; echo "Error: Cask 'broken' is not installed." >&2; exit 1 ;;
    "list --cask --versions broken") exit 1 ;;
esac
STUB
chmod +x "$stub_bin/brew"
out="$(PATH="$stub_bin:$PATH" with_libs '
    snapshot="$(brew_versions)"
    printf "%s\n" "$snapshot"
    upgrade_agent_cask "Broken" broken
    echo "went on"')"
if [[ "$out" == "good-app 2.0"$'\n'"jq 1.8"$'\n'*"went on"$'\n'"rc=0" ]]; then
    ok "7. a package that brew cannot list does not end the run, and the others are in the snapshot"
else
    bad "7. broken package" "$out"
fi

# 8. A marked command: the person never sees the mark, and the report of the hook keeps it for rigz.
out="$(TERM=xterm RIGZ_RESULT="$tmp_dir/marked.json" with_libs '
    source "$1/lib/common.sh"
    bump() { printf "  ⬆️   B 1.0 -> 2.0 (bump: %s)\n" "$(advice_command "rigz x -u")"; }
    bump
    try_step_notes "pins" bump
    report_section "rigz update y"
    note_failure "one"
    print_group "By hand" "declined (run: {{run: rigz z}}; or: {{run: rigz w}})"
    report_hook_result "fine"')"
details="$(jq -r '.details | join("|")' "$tmp_dir/marked.json")"
if [[ "$out" != *"{{"* && "$(grep -c '(bump: rigz x -u)' <<<"$out")" -eq 2 && "$out" == *"declined (run: rigz z; or: rigz w)"* \
    && "$details" == "review: B 1.0 -> 2.0 (bump: {{run: rigz x -u}})|failed: one (re-run: {{run: rigz update y}})" ]]; then
    ok "8. a marked command is plain for a person and keeps its mark in the report"
else
    bad "8. marks" "$out / $details"
fi

# 9. A note names a command of rigz with the mark, or it gets no color.
unmarked="$(cd "$ROOT" && grep -rnE '(note_action|note_skipped|hook_note|hook_exit|hook_result) ' lib modules --include='*.sh' | grep -vE '/tests/|:[[:space:]]*#' \
    | sed -E 's/\{\{run: [^}]*(\}[^}]+)?\}\}//g' | grep -E '(: |\()(RIGZ_[A-Z_]+=[^ ]+ )?rigz [a-z]' || true)"
if [[ -z "$unmarked" ]]; then ok "9. every command of rigz in a note has the mark"; else bad "9. commands without {{run: ...}}" "$unmarked"; fi

# 10. The live line of a marked step: an odd byte does not fail the step, a "}" in the command keeps no
#     mark, and a failure without a section has no empty command.
out="$(LC_ALL=en_US.UTF-8 RIGZ_RESULT="$tmp_dir/odd.json" with_libs '
    source "$1/lib/common.sh"
    odd() { printf "a \377 byte\n"; advice_command "echo \${X} -a"; echo; advice_command "echo \${Y}"; echo; }
    try_step_notes "odd" odd
    note_failure "alone"
    report_hook_result "fine"' | LC_ALL=C tr -d '\377')"
details="$(jq -r '.details | join("|")' "$tmp_dir/odd.json")"
if [[ "$out" == *"a  byte"*$'\necho ${X} -a\necho ${Y}\n'* && "$out" != *"{{"* && "$details" == "failed: alone" ]]; then
    ok "10. a marked step survives an odd byte and a brace, and a failure without a section names no command"
else
    bad "10. odd output" "$out / $details"
fi

# 11. On a terminal a live line has the looks of the summary: the same codes as rigzStyle gives.
out="$(with_libs '
    _rigz_color_on() { return 0; }
    bump() { RIGZ_MARK_COMMANDS=1; echo "B (bump: {{run: RIGZ_A=1 rigz x -u --to=<n> <name> && rigz y}})"; }
    try_step_notes "pins" bump
    hook_say "no command; {{run: echo \${X}}}, {{run: op read \"a -b\"}}"' | sed $'s/\033\\[/^/g')"
want='B (bump: ^35mRIGZ_A=1^39m ^32mrigz^39m ^32mx^39m ^36m-u^39m ^36m--to^39m^32m=<n>^39m ^4;33m<name>^24;39m && ^32mrigz^39m ^32my^39m)
no command; ^32mecho^39m ^32m${X}^39m, ^32mop read "a -b"^39m
rc=0'
if [[ "$out" == "$want" ]]; then
    ok "11. a live line colors a command as the summary does, and nothing else"
else
    bad "11. live colors" "$out"
fi

# 12. An update names a command of rigz through hook_say, or the line has no color.
plain_lines="$(cd "$ROOT" && grep -nE '(echo|printf) .*rigz (update|setup|sec|ai|sbx|apps|tool) ?' modules/*/hooks/update.sh modules/apps/lib/update.*.sh lib/winget.sh || true)"
if [[ -z "$plain_lines" ]]; then ok "12. every line of an update that names a command of rigz goes through hook_say"; else bad "12. lines without hook_say" "$plain_lines"; fi

printf "report unit tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
