#!/usr/bin/env bash
# The rules of scripts/release-gate.sh: which runs of ci let a release through. A gate that is too
# wide publishes a commit that a job never saw. gh is a stub that answers from files.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# gh api <path> --jq <filter>
set -euo pipefail
case "$2" in
    repos/o/r/actions/workflows/ci.yml/runs\?head_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\&*) file="$GATE_DATA/runs.json" ;;
    repos/o/r/actions/runs/*/jobs\?*)
        id="${2#repos/o/r/actions/runs/}"
        file="$GATE_DATA/jobs-${id%%/*}.json"
        ;;
    *) echo "unexpected call: $*" >&2; exit 1 ;;
esac
[[ -f "$file" ]] || { echo "HTTP 503" >&2; exit 1; }
jq -r "$4" "$file"
STUB
chmod +x "$tmp/bin/gh"
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

# run <id> <event> <status> <conclusion, or null>
run() {
    local c="\"$4\""
    [[ "$4" != null ]] || c=null
    printf '{"id":%s,"event":"%s","status":"%s","conclusion":%s}' "$1" "$2" "$3" "$c"
}
runs() { local IFS=,; printf '{"workflow_runs":[%s]}' "$*" >"$data/runs.json"; }
# jobs <id> <conclusion>...
jobs() {
    local id="$1" c list="" n=0
    shift
    for c in "$@"; do n=$((n + 1)); list+="${list:+,}{\"name\":\"job $n\",\"conclusion\":\"$c\"}"; done
    printf '{"jobs":[%s]}' "$list" >"$data/jobs-$id.json"
}
fresh() { data="$(mktemp -d "$tmp/data.XXXXXX")"; }
# expect <name> <exit code> <text of the output>
expect() {
    local rc=0 out
    out="$(PATH="$tmp/bin:$PATH" GATE_DATA="$data" GITHUB_REPOSITORY=o/r bash "$ROOT/scripts/release-gate.sh" "$sha" 2>&1)" || rc=$?
    if [[ "$rc" -eq "$2" && "$out" == *"$3"* ]]; then ok "$1"; else bad "$1" "want $2 and '$3', got $rc: $out"; fi
}

fresh; runs "$(run 1 push completed success)"; jobs 1 success success
expect "1. a run in which every job passed lets the release through" 0 "run 1 (push) passed every job"
fresh; runs "$(run 1 push completed success)"; jobs 1 success skipped
expect "2. a green run that left a job out does not" 4 "job 2 (skipped)"
fresh; runs "$(run 2 workflow_dispatch completed success)" "$(run 1 push completed success)"; jobs 1 success skipped; jobs 2 success success
expect "3. a full run by hand makes up for it" 0 "run 2 (workflow_dispatch) passed every job"
fresh; runs "$(run 1 push completed success)" "$(run 2 schedule completed success)"; jobs 1 success skipped; jobs 2 success success
expect "3b. also when it is not the first in the list" 0 "run 2 (schedule) passed every job"
fresh; runs "$(run 1 push completed failure)"; jobs 1 success success
expect "4. a red run does not" 4 "result: failure"
fresh; runs "$(run 1 push in_progress null)"; jobs 1 success success
expect "5. a run that is not finished does not" 4 "is in_progress"
fresh; runs "$(run 1 pull_request completed success)"; jobs 1 success success
expect "6. a run of a pull request does not" 4 "no run of ci passed every job"
fresh; runs
expect "7. a commit without a run does not" 4 "gh workflow run ci.yml --ref"
fresh
expect "8. runs that cannot be read stop the release" 4 "cannot read the runs of ci"
fresh; runs "$(run 1 push completed success)"
expect "8b. so do jobs that cannot be read" 4 "cannot read the jobs of run 1"
fresh; runs "$(run 1 push completed success)"; jobs 1
expect "8c. and a run with no job" 4 "cannot read the jobs of run 1"

rc=0
GITHUB_REPOSITORY=o/r bash "$ROOT/scripts/release-gate.sh" v1.0.0 >/dev/null 2>&1 || rc=$?
if [[ "$rc" -eq 2 ]]; then ok "9. a tag name in place of the commit is a wrong argument"; else bad "9. wrong argument" "exit $rc"; fi

# 10. Each job that can write or publish waits for the gate, directly or through another job.
faults=""
for pair in release.yml:release:gate release.yml:homebrew:release feature.yml:publish:gate; do
    IFS=: read -r file job need <<<"$pair"
    awk -v job="  $job:" -v need="    needs: $need" '$0 == job { on = 1; next } on && /^  [a-z]/ { on = 0 } on && $0 == need { found = 1 } END { exit !found }' \
        "$ROOT/.github/workflows/$file" || faults+=" $file:$job"
done
if [[ -z "$faults" ]]; then ok "10. the jobs that publish wait for the gate"; else bad "10. no gate" "$faults"; fi

printf "release-gate tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
