# Compact triage view of a SkillEvaluator JSON report.
# Input: report JSON. Args: --slurpfile triage <file>, --argjson top <n>.
def bucket_of($f):
    ([ $triage[0].rules[] | select(.check as $re | $f.check_name | test($re)) ][0]) as $r
    | if $r then {bucket: $r.bucket, note: $r.note}
      elif ($f.severity | IN("critical","high","medium")) then {bucket: "fix", note: null}
      else {bucket: "minor", note: null} end;

def occ($f): ($f.occurrences[0] // {}) | (.file_path // "") + (if .line_number then ":\(.line_number)" else "" end);

def sevrank: {"critical":0,"high":1,"medium":2,"low":3,"info":4}[.] // 5;

def coverage_gap: test("incomplete analysis|did not complete|analysis_completeness"; "i");

(.quality_summary[0] // null) as $q
| [ .results[] | select(.passed == false) ] as $failed
| [ $failed[] | (.legacy.errors // []) as $e
    | {validator, status,
       hard: (if .status == "failed" then [ $e[] | select(coverage_gap | not) ] else [] end),
       gaps: (if .status == "failed" then [ $e[] | select(coverage_gap) ] else $e end),
       scanners: (.incomplete_scans // [])} ] as $split
| [ .results[].findings[] | select(.category != "HARNESS") ] as $all
| ( $all
    | map(. + bucket_of(.))
    | group_by(.bucket + "|" + .check_name)
    | map({
        bucket: .[0].bucket,
        check: .[0].check_name,
        severity: (map(.severity) | sort_by(sevrank) | .[0]),
        count: length,
        message: (.[0].message | gsub("\n"; " ") | .[0:110]),
        where: occ(.[0]),
        note: .[0].note,
        fix: (.[0].suggestion // null | if . then (gsub("\n"; " ") | .[0:140]) else null end)
      })
    | sort_by([ (.severity | sevrank), -.count ])
  ) as $groups
| ([ .harness_compatibility[]?[]? | .status ]) as $h
| {
    schema: 1,
    kind: (if ([.results[].validator] | any(startswith("Plugin"))) then "group" else "skill" end),
    skill: (if ([.results[].validator] | any(startswith("Plugin")))
            then (.target_path | split("/") | last)
            else (.skills[0].name // "?") end),
    skills: (if ([.results[].validator] | any(startswith("Plugin")))
             then ([.skills[].name | capture("^\\[(?<s>[^]]+)\\]").s?] | unique) else null end),
    gate: .overall_status,
    publication: .publication_status,
    quality: (if $q then {
        score: $q.overall_score, grade: $q.grade,
        dimensions: ($q.dimensions | with_entries({key, value: .value.score}))
      } else null end),
    blocking: [ $split[] | select(.hard | length > 0) | {validator, errors: .hard} ],
    incomplete: [ $split[] | select((.gaps | length > 0) or (.scanners | length > 0))
                  | {validator, scanners, reasons: (.gaps | map(gsub("\n"; " ") | .[0:240]))} ],
    buckets: ($groups | group_by(.bucket) | map({key: .[0].bucket, value: .}) | from_entries),
    harness: {loads: ($h | map(select(. == "loads")) | length), total: ($h | length)},
    not_proven: ([ (if has("tier2") and .tier2 != null then empty else "Tier 2 (deduplication, LLM review) not run" end),
                   "Tier 3 (live agent lift) not run: unsupported in the sandbox" ])
  }
