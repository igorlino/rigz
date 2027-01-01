#!/usr/bin/env bash
# lib/report.sh
# Steps and summary for long runs such as rigz update: run each step without stopping at a failure,
# record what changed, what needs review, what was skipped and what failed, and print one summary
# at the end. SOURCE this file; it only defines functions and the variables below.
#
# Portable: it runs on macOS too, so it must run on stock macOS bash 3.2 (no mapfile,
# no associative arrays, ${arr[@]+"${arr[@]}"} for an array that may be empty) and BSD tools.
# It does not set shell options; the caller keeps its own.

# What the run did. A failure entry is "label|re-run hint".
failures=()
upgraded=()
actions=()
skipped_steps=()
# Re-run hint for the running section (report_section); note_failure adds it to a failure.
SECTION_HINT=""
# Temporary files that report_cleanup removes.
REPORT_TMP_FILES=()
REPORT_START=$SECONDS

# Starts a section whose failures are re-run with command $1 (e.g. "rigz update apps").
report_section() { SECTION_HINT="$1"; }

note_upgraded() { upgraded+=("$1"); }
note_action() { actions+=("$1"); }
note_skipped() { skipped_steps+=("$1"); }
# Records failure $1, re-run with command $2 (default: the section's).
note_failure() { failures+=("$1|${2:-$SECTION_HINT}"); }

# Prints the number of failures so far: a step that try_step ran failed when the count grew.
report_failure_count() { echo "${#failures[@]}"; }

# Drops the failures whose label starts with $1 (a per-package result replaces the step's exit code).
report_drop_failures() {
    local prefix="$1" f kept=()
    for f in ${failures[@]+"${failures[@]}"}; do
        [[ "$f" == "$prefix"* ]] || kept+=("$f")
    done
    failures=(${kept[@]+"${kept[@]}"})
}

# Creates a temporary file that report_cleanup removes and sets REPORT_TMPFILE to its path. Call it in
# the main shell, not in $(...), or the cleanup list never sees the file.
report_tmpfile() {
    REPORT_TMPFILE="$(mktemp)"
    REPORT_TMP_FILES+=("$REPORT_TMPFILE")
}

# Removes the temporary files; call it from the caller's EXIT trap.
report_cleanup() {
    [[ ${#REPORT_TMP_FILES[@]} -gt 0 ]] && rm -f "${REPORT_TMP_FILES[@]}"
    return 0
}

# Prints each line of text $2 with prefix $1.
report_indent() {
    local line
    while IFS= read -r line; do printf '%s%s\n' "$1" "$line"; done <<<"$2"
}

# Runs one step "$2..." labeled $1; on failure prints the exit code, records it with the section's
# re-run hint, and continues (never fails silently). Returns 0.
try_step() {
    local label="$1"
    shift
    local rc=0
    "$@" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        printf "  ⚠️  %s failed (exit %s); continuing.\n" "$label" "$rc"
        note_failure "$label"
    fi
}

# Run one update step like try_step, and add each "⬆️" line it prints (a newer release that needs a
# reviewed bump) to the summary's actions. For report-only steps that need no terminal. The step marks
# its commands through advice_command; the person who watches sees them without the mark.
try_step_notes() {
    local label="$1" out line
    shift
    report_tmpfile
    out="$REPORT_TMPFILE"
    try_step "$label" run_tee_marked "$out" "$@"
    while IFS= read -r line; do
        line="$(sed -E 's/^[[:space:]]*⬆️[[:space:]]*//; s/[[:space:]]+/ /g' <<<"$line")"
        note_action "$line"
    done < <(grep '⬆️' "$out" || true)
}

# Run "$2..." with its output shown live and copied to file $1.
run_tee() {
    local file="$1" rc=0
    shift
    { "$@" 2>&1 | tee "$file"; } && rc=0 || rc=$?
    return "$rc"
}

# run_tee for a step that marks its commands (advice_command): the file keeps the marks.
run_tee_marked() {
    local file="$1" rc=0 on="" off=""
    shift
    if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != dumb ]]; then
        on=$'\033[32m' off=$'\033[39m'
    fi
    # LC_ALL=C: the sed of macOS fails on a byte that is no UTF-8, and the step would count as failed.
    # -u: each line shows when it comes, also in a file or a pipe.
    { RIGZ_MARK_COMMANDS=1 "$@" 2>&1 | tee "$file" \
        | LC_ALL=C sed -u -E "s/\{\{run: (([^}]|\}[^}])*\}?)\}\}/$on\\1$off/g"; } && rc=0 || rc=$?
    return "$rc"
}

# Runs "$@" without output, and prints the output (indented) only when it fails.
run_quiet() {
    local out rc=0
    out="$("$@" 2>&1)" || rc=$?
    [[ "$rc" -eq 0 ]] || report_indent "      " "$out"
    return "$rc"
}

# Runs "$2..." with its output in file $1 only; prints the last lines of it when the step fails.
run_logged_to() {
    local file="$1" rc=0
    shift
    "$@" >"$file" 2>&1 || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        echo "    (last lines of the output)"
        tail -n 20 "$file" | sed 's/^/    /'
    fi
    return "$rc"
}

# Runs check "$3..." quietly and prints only the lines that need attention (⚠️, ❌), under their
# "==>" heading, then one line with the ✅ count. $1 names the checks, $2 is the command for details.
# When the step fails without such a line, prints its whole output.
run_compact() {
    local label="$1" details="$2" out rc=0 passed issues
    shift 2
    out="$("$@" 2>&1)" || rc=$?
    passed="$(grep -c '✅' <<<"$out" || true)"
    issues="$(awk '/^==> / { head = $0; shown = 0; next }
        /⚠️|❌|✖/ { if (!shown && head != "") { print "  " head; shown = 1 } print }' <<<"$out")"
    [[ -n "$issues" ]] && printf '%s\n' "$issues"
    if [[ "$rc" -ne 0 && -z "$issues" ]]; then
        printf '%s\n' "$out"
    fi
    if [[ "$rc" -eq 0 ]]; then
        printf "  ✅  %s: %d ok%s (details: %s)\n" "$label" "$passed" "${issues:+, see the lines above}" "$details"
    fi
    return "$rc"
}

# Prints summary heading $1 and its entries "$2...", or nothing when there are none.
print_group() {
    local title="$1" entry
    shift
    [[ $# -gt 0 ]] || return 0
    printf "  %s (%d):\n" "$title" "$#"
    for entry in "$@"; do printf "    - %s\n" "$(hook_plain "$entry")"; done
}

# Prints the summary of the run named $1 (e.g. "Update"): time, upgraded, needs review, skipped, and
# failed with the re-run command. Returns 1 when a step failed.
report_summary() {
    local name="$1" elapsed f failed_lines=()
    elapsed=$((SECONDS - REPORT_START))
    echo
    printf "==> Summary (%dm%02ds)\n" $((elapsed / 60)) $((elapsed % 60))
    print_group "Upgraded" ${upgraded[@]+"${upgraded[@]}"}
    print_group "Needs review" ${actions[@]+"${actions[@]}"}
    print_group "Skipped" ${skipped_steps[@]+"${skipped_steps[@]}"}
    for f in ${failures[@]+"${failures[@]}"}; do failed_lines+=("${f%%|*} (re-run: ${f#*|})"); done
    print_group "Failed" ${failed_lines[@]+"${failed_lines[@]}"}
    if [[ ${#upgraded[@]} -eq 0 && ${#actions[@]} -eq 0 && ${#skipped_steps[@]} -eq 0 && ${#failures[@]} -eq 0 ]]; then
        echo "  Nothing changed."
    fi
    echo
    if [[ ${#failures[@]} -gt 0 ]]; then
        echo "⚠️  $name finished with ${#failures[@]} failed step(s)."
        return 1
    fi
    echo "✅ $name complete!"
}

# Ends a hook with what the run recorded: each upgrade, note, skipped step and failure becomes a
# line of the summary of rigz, and the result is failed when a step failed, needs-person when a
# step was skipped because nobody could act, changed when something was upgraded, else ok with
# message $1. Needs lib/engine.sh.
report_hook_result() {
    local good="$1" f
    for f in ${upgraded[@]+"${upgraded[@]}"}; do hook_note "upgraded: $f"; done
    for f in ${actions[@]+"${actions[@]}"}; do hook_note "review: $f"; done
    for f in ${skipped_steps[@]+"${skipped_steps[@]}"}; do hook_note "skipped: $f"; done
    for f in ${failures[@]+"${failures[@]}"}; do
        # A failure outside a section has no command to run again.
        if [[ -n "${f#*|}" ]]; then hook_note "failed: ${f%%|*} (re-run: {{run: ${f#*|}}})"; else hook_note "failed: ${f%%|*}"; fi
    done
    if [[ ${#failures[@]} -gt 0 ]]; then
        hook_exit failed "${#failures[@]} step(s) failed" "$SECTION_HINT"
    fi
    if [[ ${#skipped_steps[@]} -gt 0 ]]; then
        hook_exit needs-person "${#skipped_steps[@]} step(s) wait for a person" "$SECTION_HINT"
    fi
    if [[ ${#upgraded[@]} -gt 0 ]]; then
        hook_exit changed "${#upgraded[@]} upgraded"
    fi
    hook_exit ok "$good"
}
