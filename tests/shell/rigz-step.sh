#!/usr/bin/env bash
# Stands in for the binary where a script asks rigz to run a command as root (lib/engine.sh,
# run_elevated and elevation_ready) or for a pinned download (fetch_pinned, pinned_version). A
# shell test has no binary; the real "rigz step" and "rigz pkg" are tested in Go. The sudo of the
# test, a stand-in on PATH, records what would have run as root. A download is a file of the
# test: RIGZ_TEST_DOWNLOADS names a folder with one file for each id, and nothing is downloaded.
set -euo pipefail
ready() { sudo -n true 2>/dev/null; } # idiom-ok: no-sudo-in-scripts (this file stands in for rigz, the one caller of sudo)
case "${1:-} ${2:-}" in
    "step --ready")
        ready || exit 3
        ;;
    "step --elevated")
        shift 3
        ready || exit 3
        exec sudo -n -- "$@" # idiom-ok: no-sudo-in-scripts (as above)
        ;;
    "apps "*)
        # The apps group is run by the binary itself; a hook that calls it gets the real one.
        exec "${RIGZ_TEST_BIN:?a test that runs the apps group sources tests/shell/rigz-bin.sh}" "$@"
        ;;
    "pkg fetch")
        file="${RIGZ_TEST_DOWNLOADS:-}/${3:-}"
        if [[ -z "${RIGZ_TEST_DOWNLOADS:-}" || ! -f "$file" ]]; then
            echo "rigz-step.sh: the test gave no file for the download '${3:-}' (RIGZ_TEST_DOWNLOADS)" >&2
            exit 1
        fi
        printf '%s\n' "$file"
        ;;
    "pkg version")
        printf '%s\n' "${RIGZ_TEST_VERSION:-v0.0.0-test}"
        ;;
    *)
        echo "rigz-step.sh: stands in for 'rigz step' and 'rigz pkg', and passes 'rigz apps' on, not for: rigz $*" >&2
        exit 2
        ;;
esac
