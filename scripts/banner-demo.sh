#!/usr/bin/env bash
# banner-demo.sh: prints the terminal of the README banner, as the binary prints it today.
# It runs `rigz doctor` and `rigz doctor --fix` on the three modules of tests/fixtures/banner,
# with the shared library of this checkout, in a temporary home folder: one module has a fault,
# the repair writes a mark in that folder, and nothing on the machine changes.
#
# Usage: banner-demo.sh            print the transcript (docs/assets/banner.txt holds it)
#        banner-demo.sh -s         print the demos of the website (site/demo.js holds them): the
#                                  same two runs and `rigz module list`, as a script for the page
#        banner-demo.sh -o         print what an overlay with a command name of its own gives
#                                  (docs/assets/overlay.txt holds it): the overlay of
#                                  tests/fixtures/overlay-demo, whose name `kit` rigz writes as a
#                                  shim of justz below the temporary folder. Needs just and justz
# Needs: RIGZ_ROOT (just sets it), the binary ./rigz or Go, bash 5 for the hooks, and jq for -s and -o.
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

if [[ "${1:-}" == "-o" ]]; then
    # The overlay is in use as its author has it (rigz overlay add --dev): only a person at a
    # terminal can approve one, so the run writes the registration itself, as the tests do.
    cp -R "$RIGZ_ROOT/tests/fixtures/overlay-demo" "$tmp/kit"
    mkdir -p "$tmp/config/rigz" "$tmp/shims" "$tmp/bin"
    jq -n --arg a "$tmp/kit" '{schema: 1, overlays: [{name: "kit", path: $a, origin: $a, dev: true, approved: {}}]}' \
        > "$tmp/config/rigz/overlays.json"
    ln -s "$rigz" "$tmp/bin/rigz"
    # The shim starts justz and the recipes start rigz, both by name. A folder of PATH that has
    # a kit of its own would keep justz from writing the name.
    path="$(tr ':' '\n' <<<"$PATH" | while IFS= read -r d; do [[ -e "$d/kit" || -e "$d/kith" ]] || printf '%s\n' "$d"; done | paste -sd: -)"
    name() {
        local want="$1" rc=0
        shift
        printf '$ %s\n' "$*"
        (cd "$tmp" && env -i PATH="$tmp/shims:$tmp/bin:$path" HOME="$tmp/home" NO_COLOR=1 COLUMNS=90 RIGZ_NONINTERACTIVE=1 \
            RIGZ_PLATFORM_DESKTOP=1 RIGZ_BREW_PLACES="${RIGZ_BREW_PLACES-}" JUSTZ_SHIM_DIR="$tmp/shims" JUSTZ_CONFIG_DIR="$tmp/justz" \
            XDG_STATE_HOME="$tmp/state" XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache" \
            "$@" 2>"$tmp/err") || rc=$?
        if [[ "$rc" -ne "$want" ]]; then
            printf 'banner-demo: %s ended with %s, not %s\n' "$*" "$rc" "$want" >&2
            cat "$tmp/err" >&2
            exit 1
        fi
    }
    name 0 rigz overlay names >/dev/null
    name 0 kit
    name 0 kith status
    name 0 kit status
    name 0 kit --which git
    exit 0
fi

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
