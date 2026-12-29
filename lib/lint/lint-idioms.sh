#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# lib/lint/lint-idioms.sh
# Idiom lint for `just check`: finds shell calls that a lesson in lib/lint/lessons.json forbids
# and that ShellCheck does not report, such as a call that passes with GNU tools and fails
# with the BSD tools of macOS. The patterns are in lib/lint/shell-idioms.json, one per lesson.
# Every hit fails the run. A comment line is not checked. One justified case gets
# `# idiom-ok: <lesson id>` at the end of its line, with the reason.
# Usage: lint-idioms.sh [path...]   default: every tracked or new (not ignored) *.sh file

ROOT="$RIGZ_ROOT"
IDIOMS="${SHELL_IDIOMS_PATH:-$ROOT/lib/lint/shell-idioms.json}"
LESSONS="${LESSONS_PATH:-$ROOT/lib/lint/lessons.json}"

if ! command -v jq >/dev/null 2>&1; then
    echo "error: jq not found - install it: brew install jq" >&2
    exit 1
fi
for f in "$IDIOMS" "$LESSONS"; do
    if ! jq -e . "$f" >/dev/null 2>&1; then
        echo "error: cannot read $f as JSON" >&2
        exit 1
    fi
done

# Each idiom names a lesson that exists and has a pattern and a message: a pattern without
# its lesson has no reason on record.
bad="$(jq -r --slurpfile l "$LESSONS" '
    ($l[0].lessons | map(.id)) as $ids
    | .idioms | to_entries[]
    | .key as $i | .value
    | if (.lesson // "") == "" then "idiom \($i): no lesson"
      elif (.lesson as $x | $ids | index($x)) == null then "idiom \($i): \(.lesson) is not a lesson in lib/lint/lessons.json"
      elif (.pattern // "") == "" then "idiom \($i) (\(.lesson)): no pattern"
      elif (.message // "") == "" then "idiom \($i) (\(.lesson)): no message"
      else empty end' "$IDIOMS")" || { echo "error: $IDIOMS has no idioms list" >&2; exit 1; }
if [[ -n "$bad" ]]; then
    printf 'error: %s\n' "$bad" >&2
    exit 1
fi

# Paths from the caller are made absolute: the check runs from the repository root, so that
# the default list and the report use paths relative to it.
files=()
for f in "$@"; do
    [[ "$f" == /* ]] || f="$PWD/$f"
    files+=("$f")
done
cd "$ROOT"

if [[ ${#files[@]} -eq 0 ]]; then
    # Captured first: a failed listing (no git, not a checkout) must fail the check.
    if ! listed="$(git ls-files -co --exclude-standard '*.sh')"; then
        echo "error: git could not list the shell scripts of $ROOT" >&2
        exit 1
    fi
    while IFS= read -r f; do
        # A tracked file that is deleted in the working tree is still listed.
        [[ -f "$f" ]] && files+=("$f")
    done <<<"$listed"
fi
if [[ ${#files[@]} -eq 0 ]]; then
    echo "no shell scripts to check"
    exit 0
fi

hits=0
count="$(jq -r '.idioms | length' "$IDIOMS")"
for (( i = 0; i < count; i++ )); do
    lesson="$(jq -r ".idioms[$i].lesson" "$IDIOMS")"
    pattern="$(jq -r ".idioms[$i].pattern" "$IDIOMS")"
    message="$(jq -r ".idioms[$i].message" "$IDIOMS")"
    # -H: the file name is printed also when one file is checked. grep exits 1 with no match
    # and 2 on a bad pattern; a bad pattern must fail the check, not pass as "no hit".
    rc=0
    found="$(grep -HnE -- "$pattern" "${files[@]}" 2>&1)" || rc=$?
    if [[ $rc -gt 1 ]]; then
        printf 'error: the pattern of %s does not work with this grep: %s\n' "$lesson" "$found" >&2
        exit 1
    fi
    [[ -n "$found" ]] || continue
    while IFS= read -r line; do
        text="${line#*:}"; text="${text#*:}"
        # A comment line shows the call, it does not run it.
        [[ "$text" =~ ^[[:space:]]*# ]] && continue
        [[ "$text" == *"# idiom-ok: $lesson"* ]] && continue
        loc="${line%%:*}"; rest="${line#*:}"; loc+=":${rest%%:*}"
        printf '%s: %s: %s\n    %s\n' "$loc" "$lesson" "$message" "${text#"${text%%[![:space:]]*}"}"
        hits=$(( hits + 1 ))
    done <<<"$found"
done

if [[ $hits -gt 0 ]]; then
    printf '\n%d idiom finding(s). The reason of each is its lesson: rigz features -L\n' "$hits" >&2
    exit 1
fi
