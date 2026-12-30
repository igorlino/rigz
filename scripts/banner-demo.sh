#!/usr/bin/env bash
# banner-demo.sh: prints the terminal of the README banner, as the binary prints it today.
# It runs `rigz doctor` and `rigz doctor --fix` on the three modules of tests/fixtures/banner,
# with the shared library of this checkout, in a temporary home folder: one module has a fault,
# the repair writes a mark in that folder, and nothing on the machine changes.
#
# Usage: banner-demo.sh            print the transcript (docs/assets/banner.txt holds it)
#        banner-demo.sh -s         print the demos of the website (site/demo.js holds them): the
#                                  same two runs and `rigz module list`, as a script for the page
# Needs: RIGZ_ROOT (just sets it), the binary ./rigz or Go, bash 5 for the hooks, and jq for -s.
# Exit: 0, or 1 when a run did not end as the scene needs it.
set -euo pipefail
: "${RIGZ_ROOT:?run this through just, or set RIGZ_ROOT to the checkout}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

rigz="$RIGZ_ROOT/rigz"
if [[ ! -x "$rigz" ]]; then
    rigz="$tmp/rigz"
    (cd "$RIGZ_ROOT" && go build -o "$rigz" ./cmd/rigz)
fi

# A root of its own: the fixture modules, the manifest of the core (it declares doctor), the library.
root="$tmp/root"
mkdir -p "$root/modules/core" "$tmp/home/.banner-fixture"
cp -R "$RIGZ_ROOT/tests/fixtures/banner/modules/." "$root/modules/"
cp "$RIGZ_ROOT/modules/core/module.json" "$root/modules/core/"
cp -R "$RIGZ_ROOT/lib" "$root/lib"
# Two modules are in order, the third is not.
touch "$tmp/home/.banner-fixture/tool-git" "$tmp/home/.banner-fixture/tool-node"

# out <expected exit> <words of rigz>: what rigz printed on standard output.
out() {
    local want="$1" rc=0
    shift
    env -i PATH="$PATH" HOME="$tmp/home" NO_COLOR=1 COLUMNS=80 RIGZ_ROOT="$root" RIGZ_NONINTERACTIVE=1 \
        RIGZ_BREW_PLACES="${RIGZ_BREW_PLACES-}" \
        XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache" \
        "$rigz" "$@" 2>"$tmp/err" || rc=$?
    if [[ "$rc" -ne "$want" ]]; then
        printf 'banner-demo: rigz %s ended with %s, not %s\n' "$*" "$rc" "$want" >&2
        cat "$tmp/err" >&2
        exit 1
    fi
}

if [[ "${1:-}" == "-s" ]]; then
    # One demo for each tab of the page, in the order of the tabs.
    out 0 module list > "$tmp/list"
    out 1 doctor > "$tmp/doctor"
    out 0 doctor --fix > "$tmp/fix"
    printf '// Written by scripts/banner-demo.sh -s from the binary, run on tests/fixtures/banner. Run `just banner`; do not edit by hand.\n'
    printf 'window.RIGZ_DEMOS = '
    jq -n --rawfile doctor "$tmp/doctor" --rawfile fix "$tmp/fix" --rawfile list "$tmp/list" '[
        {cmd: "rigz doctor", out: $doctor},
        {cmd: "rigz doctor --fix", out: $fix},
        {cmd: "rigz module list", out: $list}
      ] | map(.out |= sub("\n+$"; ""))'
    printf ';\n'
    exit 0
fi

printf '$ rigz doctor\n'
out 1 doctor
printf '$ rigz doctor --fix\n'
out 0 doctor --fix
