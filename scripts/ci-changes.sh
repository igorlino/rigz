#!/usr/bin/env bash
# ci-changes.sh: for the ci workflow, says which jobs the change needs. It prints two lines for
# $GITHUB_OUTPUT:
#   code=true|false      false when only Markdown files and docs/ changed
#   product=true|false   true when a file changed that the first run or the Feature installs or runs
# EVENT is the name of the event, BASE the commit before the change. Without a base that git can
# read (a first push, a rewritten history), and for an event that is not a push or a pull
# request, both are true: every job runs.
# Usage: ci-changes.sh            reads the changed files from git
#        ci-changes.sh --files    reads them from standard input, one a line (for the test)
set -euo pipefail

all() {
    echo "ci-changes: $1; every job runs" >&2
    printf 'code=true\nproduct=true\n'
    exit 0
}

if [[ "${1:-}" == "--files" ]]; then
    files="$(cat)"
else
    case "${EVENT:-}" in
        push | pull_request) ;;
        *) all "the event is ${EVENT:-not set}" ;;
    esac
    base="${BASE:-}"
    [[ "$base" =~ ^[0-9a-f]{40}$ && "$base" != 0000000000000000000000000000000000000000 ]] || all "no commit before the change"
    git fetch --quiet --depth=1 origin "$base" 2>/dev/null || all "git cannot fetch $base"
    files="$(git diff --name-only "$base" HEAD)" || all "git cannot compare $base with HEAD"
fi
[[ -n "$files" ]] || all "no changed file"

code=false
product=false
while IFS= read -r f; do
    case "$f" in
        *.md | docs/*) continue ;;
    esac
    code=true
    case "$f" in
        bootstrap/* | modules/* | lib/* | cmd/* | internal/* | features/* | schema/* | go.mod | go.sum | embed.go \
            | scripts/first-run.sh | scripts/test-feature.sh | scripts/ci-changes.sh | .github/workflows/ci.yml)
            product=true
            ;;
    esac
done <<<"$files"
echo "ci-changes: code=$code product=$product" >&2
printf 'code=%s\nproduct=%s\n' "$code" "$product"
