#!/usr/bin/env bash
# release-gate.sh: for the workflows that publish, succeeds only when one run of the ci workflow on
# this commit ran every job, and every job passed.
# A green run is not enough: ci leaves out the jobs that a push cannot break, and the commit of a
# release often changes only documents. A job that was skipped therefore counts as missing.
# A run of a pull request does not count: it tests the merge with main, not the commit.
# Usage: release-gate.sh <commit>     the full hash; GITHUB_REPOSITORY names the repository
# It reads with gh and changes nothing. Exit: 0 passed, 2 wrong argument, 4 no such run, or the
# runs cannot be read.
set -euo pipefail

commit="${1:-}"
repo="${GITHUB_REPOSITORY:-}"
if [[ $# -ne 1 || ! "$commit" =~ ^[0-9a-f]{40}$ || ! "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    echo "usage: GITHUB_REPOSITORY=<owner>/<name> release-gate.sh <commit, 40 characters>" >&2
    exit 2
fi

unreadable() {
    echo "release-gate: cannot read $1; nothing is published" >&2
    exit 4
}

runs="$(gh api "repos/$repo/actions/workflows/ci.yml/runs?head_sha=$commit&per_page=100" \
    --jq '.workflow_runs[] | select(.event != "pull_request") | [.id, .event, .status, .conclusion // "-"] | @tsv')" \
    || unreadable "the runs of ci"

while IFS=$'\t' read -r id event status conclusion; do
    [[ -n "$id" ]] || continue
    if [[ "$status" != completed || "$conclusion" != success ]]; then
        echo "release-gate: run $id ($event) is $status, result: $conclusion"
        continue
    fi
    jobs="$(gh api "repos/$repo/actions/runs/$id/jobs?per_page=100" \
        --jq '.jobs[] | [.conclusion // "-", .name] | @tsv')" || unreadable "the jobs of run $id"
    [[ -n "$jobs" ]] || unreadable "the jobs of run $id"
    missing="$(awk -F '\t' '$1 != "success" { printf "%s%s (%s)", sep, $2, $1; sep = ", " }' <<<"$jobs")"
    if [[ -z "$missing" ]]; then
        echo "release-gate: run $id ($event) passed every job on $commit"
        exit 0
    fi
    echo "release-gate: run $id ($event) is green, but not every job passed: $missing"
done <<<"$runs"

{
    echo "release-gate: no run of ci passed every job on $commit; nothing is published."
    echo "Start one on the tag, and when it is green start the failed jobs of this run again:"
    echo "  gh workflow run ci.yml --ref <tag>"
} >&2
exit 4
