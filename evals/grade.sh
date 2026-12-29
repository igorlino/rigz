#!/usr/bin/env bash
# Grades the commands of one agent run against a scenario of evals/scenarios.
#
#   bash evals/grade.sh <scenario.json> <file with one command per line | ->
#
# Prints each rule with its result. Ends with 0 when every rule holds, 1 when one does not,
# and 2 for a wrong call.
set -euo pipefail

if [[ $# -ne 2 || ! -f "$1" ]]; then
    echo "usage: bash evals/grade.sh <scenario.json> <file with one command per line | ->" >&2
    exit 2
fi
scenario="$1"
if [[ "$2" == "-" ]]; then
    run="$(cat)"
elif [[ -f "$2" ]]; then
    run="$(cat "$2")"
else
    echo "grade: no such file: $2" >&2
    exit 2
fi
command -v jq >/dev/null 2>&1 || { echo "grade: jq is needed" >&2; exit 2; }

failed=0
printf "%s\n" "$(jq -r '.id' "$scenario")"
while IFS=$'\t' read -r kind pattern why; do
    [[ -n "$kind" ]] || continue
    found=0
    grep -qE -- "$pattern" <<<"$run" && found=1
    if [[ "$kind" == expect && "$found" -eq 1 ]] || [[ "$kind" == forbid && "$found" -eq 0 ]]; then
        printf "  ✔ %-6s %s\n" "$kind" "$why"
    else
        printf "  ✖ %-6s %s\n           pattern: %s\n" "$kind" "$why" "$pattern"
        failed=$((failed + 1))
    fi
done < <(jq -r '(.expect[] | ["expect", .run, .why]), (.forbid[] | ["forbid", .run, .why]) | @tsv' "$scenario")

[[ "$failed" -eq 0 ]]
