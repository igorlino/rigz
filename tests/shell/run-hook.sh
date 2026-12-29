#!/usr/bin/env bash
# run-hook.sh: run the hooks of the modules the way rigz does, without the binary. A shell test
# uses it to run one hook with the sudo and the downloads of the test; the engine itself is
# tested in Go. A hook that calls a command of the binary (rigz apps) gets the real one.
#
#   run-hook.sh <hook> <module>...   the one hook of each named module
#   run-hook.sh setup                install, then configure, of every module of this system
#   run-hook.sh uninstall            the uninstall hooks, in the reverse order
#
# Without RIGZ_RESULT a hook prints its result as "<status>: <message>", and its exit code is
# that of the status. The last line counts the hooks that did not exit 0, and the exit code is 1
# when there is one.
set -euo pipefail
: "${RIGZ_ROOT:?run this through a test of tests/shell}"
export RIGZ_LIB="$RIGZ_ROOT/lib"
# A hook that needs root asks the binary. Here a stand-in answers, with the sudo of the test.
export RIGZ_BIN="${RIGZ_BIN:-$(cd "$(dirname "$0")" && pwd)/rigz-step.sh}"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

ran=0
failed=0
# one <module> <hook>: run the hook when the module has it.
one() {
    local dir="$RIGZ_ROOT/modules/$1"
    [[ -f "$dir/hooks/$2.sh" ]] || return 0
    ran=$((ran + 1))
    echo "==> $1 ($2)"
    RIGZ_MODULE_ID="$1" RIGZ_MODULE_DIR="$dir" RIGZ_DATA_DIR="$dir/data" RIGZ_HOOK="$2" \
        "$BASH" "$dir/hooks/$2.sh" || failed=$((failed + 1))
}

# modules: the id of every module of this system, by id.
modules() {
    local f
    for f in "$RIGZ_ROOT"/modules/*/module.json; do
        if jq -e --arg os "$(platform_os)" '(.os // [$os]) | index($os) != null' "$f" >/dev/null; then
            f="${f%/module.json}"
            printf '%s\n' "${f##*/}"
        fi
    done
}

case "${1:-}" in
    setup)
        while IFS= read -r id; do
            before="$failed"
            one "$id" install
            [[ "$failed" -eq "$before" ]] && one "$id" configure
        done < <(modules)
        ;;
    uninstall)
        while IFS= read -r id; do one "$id" uninstall; done < <(modules | sort -r)
        ;;
    check|install|configure|update)
        hook="$1"
        shift
        for id in "$@"; do one "$id" "$hook"; done
        ;;
    *)
        echo "usage: run-hook.sh <hook> <module>... | setup | uninstall" >&2
        exit 2
        ;;
esac
echo "hooks: $ran ran, $failed failed"
[[ "$failed" -eq 0 ]]
