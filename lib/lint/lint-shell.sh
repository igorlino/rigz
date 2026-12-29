#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# lib/lint/lint-shell.sh
# Shell lint for `just check`: ShellCheck on every shell script, with the policy in .shellcheckrc.
# Every finding fails the run: errors, warnings, notes and style.
# Usage: lint-shell.sh [path...]   default: every tracked or new (not ignored) *.sh file

ROOT="$RIGZ_ROOT"
# The oldest ShellCheck that gives the same verdict on every machine: 0.12.0 added the checks for
# grep -q on a pipe under pipefail (SC2337) and for cp -r (SC2336). An older one passes code
# that fails here.
MIN_VERSION="0.12.0"

if ! command -v shellcheck >/dev/null 2>&1; then
    echo "error: shellcheck not found - install it: brew install shellcheck" >&2
    exit 1
fi

have="$(shellcheck --version 2>/dev/null | sed -n 's/^version: //p')"
IFS=. read -r have_major have_minor have_patch <<<"$have"
IFS=. read -r min_major min_minor min_patch <<<"$MIN_VERSION"
if ! [[ "$have_major" =~ ^[0-9]+$ && "${have_minor:-0}" =~ ^[0-9]+$ && "${have_patch:-0}" =~ ^[0-9]+$ ]]; then
    echo "error: cannot read the version of shellcheck (got '${have}')" >&2
    exit 1
fi
if (( have_major < min_major
    || (have_major == min_major && ${have_minor:-0} < min_minor)
    || (have_major == min_major && ${have_minor:-0} == min_minor && ${have_patch:-0} < min_patch) )); then
    echo "error: shellcheck $have is older than $MIN_VERSION - upgrade it: brew upgrade shellcheck" >&2
    exit 1
fi

# Paths from the caller are made absolute: the check runs from the repository root, because the
# paths in `# shellcheck source=` lines are relative to it.
files=()
for f in "$@"; do
    [[ "$f" == /* ]] || f="$PWD/$f"
    files+=("$f")
done
cd "$ROOT"

if [[ ${#files[@]} -eq 0 ]]; then
    # Captured first: a failed listing (no git, not a checkout) must fail the check, and a
    # process substitution would hide it and leave nothing to check.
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

exec shellcheck --rcfile "$ROOT/.shellcheckrc" --severity=style "${files[@]}" </dev/null
