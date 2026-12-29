# shellcheck shell=bash
# lib/require-bash.sh — make the calling script run under bash 5 or newer.
#
# Stock macOS ships /bin/bash 3.2. Under 3.2 an empty "${arr[@]}" is an unbound variable with
# `set -u`, `mapfile` does not exist, and `-nt` compares whole seconds, so scripts fail in ways
# that look unrelated to bash. When bash on PATH is older than 5, this file re-runs the calling
# script under Homebrew bash; when no bash 5 exists, it stops with the fix. PATH is left alone:
# prepending Homebrew's bin would also change which other tools the script finds. Nested
# `bash scripts/...` calls source this file themselves and re-run the same way.
#
# Source it from an entry script at top level, right after `set -euo pipefail` and before any
# bash 4+ syntax:
#     : "${RIGZ_LIB:?run this command through rigz}"
#     source "$RIGZ_LIB/require-bash.sh"
# rigz itself starts a script under bash 5; this file covers a script that another script starts
# with the `bash` of PATH.
# Do not source it from inside a function: "$@" there is the function's arguments.
# This file itself must parse and run under bash 3.2.
#
# RIGZ_BASH_CANDIDATES (space-separated paths) overrides where bash 5 is looked for (tests).
# RIGZ_BASH_REEXEC is set to the original (old) bash path after a re-run, so `rigz doctor` can
# report it. A candidate is used only after it proves to be bash 5+, so a re-run cannot loop.

if [ "${BASH_VERSINFO[0]:-0}" -lt 5 ]; then
    for _rigz_bash in ${RIGZ_BASH_CANDIDATES:-/opt/homebrew/bin/bash /usr/local/bin/bash}; do
        if [ -x "$_rigz_bash" ] && "$_rigz_bash" -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]' 2>/dev/null; then
            RIGZ_BASH_REEXEC="${RIGZ_BASH_REEXEC:-${BASH:-bash}}" exec "$_rigz_bash" "$0" "$@"
        fi
    done
    printf 'error: rigz needs bash 5 or newer; this is bash %s (%s).\n' "${BASH_VERSION:-?}" "${BASH:-bash}" >&2
    printf '  Install it: brew install bash\n' >&2
    printf '  Then put Homebrew first on PATH: echo '\''eval "$(/opt/homebrew/bin/brew shellenv)"'\'' >> ~/.zprofile\n' >&2
    printf '  On a new Mac, run: /bin/bash %s/bootstrap/bootstrap.sh\n' "${RIGZ_LIB%/lib}" >&2
    exit 1
fi
