#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/skill-eval/skill-eval-summary.sh
# Turn a SkillEvaluator JSON report into a short triage view: gate, quality,
# blocking errors, then findings in buckets (fix, review, convention, minor).

ROOT="$RIGZ_ROOT"
TRIAGE="${RIGZ_SKILLEVAL_TRIAGE:-$ROOT/modules/skill-eval/data/skill-eval-triage.json}"
PROGRAM="$ROOT/modules/skill-eval/skill-eval-summary.jq"

show_usage() {
    cat <<'USAGE'
Usage: skill-eval-summary.sh [-j] [-n <count>] <report.json | report-dir>

  -j, --json      Emit the summary as JSON
  -n, --top <n>   Findings shown per bucket (default 6; JSON always has all)
  -h, --help      Show this help message
USAGE
}

as_json=false
top=6
src=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -j|--json) as_json=true ;;
        -n|--top)
            [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || { echo "error: $1 needs a number" >&2; exit 2; }
            top="$2"; shift ;;
        -h|--help) show_usage; exit 0 ;;
        -*) echo "error: unknown option '$1'" >&2; exit 2 ;;
        *) src="$1" ;;
    esac
    shift
done

[[ -n "$src" ]] || { show_usage >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "error: jq not found" >&2; exit 1; }

if [[ -d "$src" ]]; then
    # shellcheck disable=SC2012  # ls -t picks the newest report; the names are written by the evaluator
    report="$(ls -t "$src"/skillevaluator-output-*.json 2>/dev/null | head -1 || true)"
    [[ -n "$report" ]] || { echo "error: no skillevaluator-output-*.json in $src" >&2; exit 1; }
else
    report="$src"
fi
[[ -f "$report" ]] || { echo "error: report not found: $report" >&2; exit 1; }

summary="$(jq --slurpfile triage "$TRIAGE" -f "$PROGRAM" "$report")"

if [[ "$as_json" == true ]]; then
    jq --arg report "$report" '. + {report: $report}' <<<"$summary"
    exit 0
fi

jq -r --argjson top "$top" --arg report "$report" '
def line($b; $title):
    (.buckets[$b] // []) as $items
    | if ($items | length) == 0 then empty else
        "", "\($title) (\($items | length))",
        ($items[:$top][] |
            "  \(.severity) \(.check) x\(.count)\(if .where != "" then "  " + .where else "" end)",
            "       \(.message)",
            (if .note then "       note: \(.note)" else empty end),
            (if .fix and ($b == "fix") then "       fix:  \(.fix)" else empty end)),
        (if ($items | length) > $top then "  ... \($items | length - $top) more (use -n or -j)" else empty end)
      end;

(if .kind == "group" then "Skill group: \(.skill)  (\(.skills | length) skills: \(.skills | join(", ")))" else "Skill: \(.skill)" end),
"Gate: \(.gate)    Publication: \(.publication)\(if .publication == "incomplete" and (.blocking | length) == 0 and (.incomplete | length) == 0 then "  (expected: higher tiers not run)" else "" end)",
(if .quality then "Quality: \(.quality.score) (\(.quality.grade))  " + ([.quality.dimensions | to_entries[] | "\(.key) \(.value)"] | join(", ")) else empty end),
(if .harness.total > 0 then "Harness: \(.harness.loads) of \(.harness.total) load" else empty end),
(if (.blocking | length) > 0 then
    "", "BLOCKING (\(.blocking | length)) - a check failed",
    (.blocking[] | "  \(.validator)", (.errors[] | "    - \(.)"))
 else "", "Blocking: none" end),
(if (.incomplete | length) > 0 then
    "", "INCOMPLETE (\(.incomplete | length)) - a scanner could not finish; the skill is not proven good or bad",
    (.incomplete[] | "  \(.validator)" + (if (.scanners | length) > 0 then " (" + (.scanners | join(", ")) + ")" else "" end),
        (.reasons[] | "    - \(.)")),
    "  note: this is a scanner coverage gap, not a skill defect; the gate stays incomplete."
 else empty end),
line("fix"; "FIX"),
line("review"; "REVIEW (context decides)"),
line("convention"; "CONVENTION (optional)"),
line("minor"; "MINOR"),
"", "Not proven: " + (.not_proven | join("; ")),
"Report: \($report)"
' <<<"$summary"
