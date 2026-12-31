#!/usr/bin/env bash
# pins-issue.sh: for the pins workflow, keeps one issue in step with `module-pins.py stale`.
# A pin that is behind: the issue is opened, or its text is replaced. No pin behind: the open
# issue is closed. It never fails for a pin that is behind: the issue is the report, and no
# check of a pull request waits for it. It fails when a source could not be read.
# Needs gh with a token that may write issues (GH_TOKEN), and python3. Run it from the root.
set -euo pipefail

title="Pinned downloads are behind their source"

report="$(python3 scripts/module-pins.py stale 2>&1)" && rc=0 || rc=$?
printf '%s\n' "$report"

number="$(gh issue list --state open --search "in:title \"$title\"" --json number,title \
    --jq "[.[] | select(.title == \"$title\")][0].number // empty")"

case "$rc" in
    0)
        if [[ -n "$number" ]]; then
            gh issue close "$number" --comment "Every pin is the newest of its source now, or has a hold with a reason."
        fi
        ;;
    1)
        body="$(mktemp)"
        trap 'rm -f "$body"' EXIT
        {
            # shellcheck disable=SC2016  # the backticks are Markdown
            printf 'The nightly run of `just pins-stale` found a pinned download with a newer version.\n\n'
            printf '```text\n%s\n```\n\n' "$report"
            # shellcheck disable=SC2016
            printf 'A person decides each one, as "Upstream updates" in `docs/security.md` says:\n\n'
            # shellcheck disable=SC2016
            printf -- '- Take it: `just pin-raise <name>` prints what a program can check, and writes the pin.\n'
            # shellcheck disable=SC2016
            printf -- '- Do not take it: a `hold` in the pin, with the version and the reason.\n\n'
            printf 'This issue is kept by the workflow: its text is replaced each night, and it is closed when no pin is behind.\n'
        } > "$body"
        if [[ -n "$number" ]]; then
            gh issue edit "$number" --body-file "$body" > /dev/null
            echo "pins-issue: issue #$number has the new list"
        else
            gh issue create --title "$title" --body-file "$body"
        fi
        ;;
    *)
        echo "pins-issue: the list could not be made (exit $rc)" >&2
        exit "$rc"
        ;;
esac
