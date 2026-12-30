#!/usr/bin/env bash
# The banner at the top of the README shows a terminal. This test proves that the terminal is
# real: docs/assets/banner.txt is what the binary prints today on tests/fixtures/banner, both
# pictures were drawn from that text, and the terminal of the website shows the same runs.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
transcript="$ROOT/docs/assets/banner.txt"

# 1. The transcript is the output of the binary, line for line.
if RIGZ_ROOT="$ROOT" bash "$ROOT/scripts/banner-demo.sh" > "$tmp/now.txt" 2> "$tmp/err.txt"; then
    if diff -u "$transcript" "$tmp/now.txt" > "$tmp/diff.txt"; then
        ok "1. docs/assets/banner.txt is what rigz prints on the fixture"
    else
        bad "1. docs/assets/banner.txt differs from the output of rigz: write it again (just banner)" "$(cat "$tmp/diff.txt")"
    fi
else
    bad "1. scripts/banner-demo.sh failed" "$(cat "$tmp/err.txt")"
fi

# 1b. The demo of the website is the output of the binary too.
if RIGZ_ROOT="$ROOT" bash "$ROOT/scripts/banner-demo.sh" -s > "$tmp/demo.js" 2> "$tmp/err.txt" \
    && diff -u "$ROOT/site/demo.js" "$tmp/demo.js" > "$tmp/diff.txt"; then
    ok "1b. site/demo.js is what rigz prints on the fixture"
else
    bad "1b. site/demo.js differs from the output of rigz: write it again (just banner)" "$(cat "$tmp/diff.txt" "$tmp/err.txt" 2>/dev/null)"
fi

# 2. Each picture names the transcript that it was drawn from.
if command -v sha256sum >/dev/null 2>&1; then
    sum="$(sha256sum "$transcript")"
else
    sum="$(shasum -a 256 "$transcript")"
fi
sum="${sum%% *}"
for svg in banner.svg banner-narrow.svg; do
    if grep -qsF -- "<!-- transcript sha256:$sum -->" "$ROOT/docs/assets/$svg"; then
        ok "2. docs/assets/$svg was drawn from this transcript"
    else
        bad "2. docs/assets/$svg is older than docs/assets/banner.txt: draw it again (just banner)"
    fi
done

# 3. A picture is an image and nothing else: no script, and no address that a reader would load.
for svg in banner.svg banner-narrow.svg; do
    if grep -qsiE '<script|<foreignObject|href=|url\((["'"'"']?)https?:' "$ROOT/docs/assets/$svg"; then
        bad "3. docs/assets/$svg holds a script or an outside reference"
    else
        ok "3. docs/assets/$svg holds no script and no outside reference"
    fi
done

# 4. The terminal of an overlay with a command name is the output of the binary, just and justz.
overlay="$ROOT/docs/assets/overlay.txt"
if command -v just >/dev/null 2>&1 && command -v justz >/dev/null 2>&1; then
    if RIGZ_ROOT="$ROOT" bash "$ROOT/scripts/banner-demo.sh" -o > "$tmp/overlay.txt" 2> "$tmp/err.txt" \
        && diff -u "$overlay" "$tmp/overlay.txt" > "$tmp/diff.txt"; then
        ok "4. docs/assets/overlay.txt is what the command name of the overlay fixture prints"
    else
        bad "4. docs/assets/overlay.txt differs from the output: write it again (just banner)" "$(cat "$tmp/diff.txt" "$tmp/err.txt" 2>/dev/null)"
    fi
else
    printf "  ⏭ 4. the output of the overlay fixture (skipped, needs just and justz)\n"
fi

# 4c. The fixture is an overlay that the check of rigz passes, so the page shows nothing that an author could not write.
if out="$(
    # shellcheck source=tests/shell/rigz-bin.sh
    source "$ROOT/tests/shell/rigz-bin.sh"
    rigz_test_bin "$tmp/check"
    "$RIGZ" module check "$ROOT/tests/fixtures/overlay-demo" 2>&1
)"; then
    ok "4c. rigz module check passes the overlay fixture"
else
    bad "4c. rigz module check fails on tests/fixtures/overlay-demo" "$out"
fi

# 4b. The README shows that transcript without the rows of the core, and changes no other line.
awk '/^  Core$/ { skip = 1 } /^  From overlays/ { skip = 0 } !skip' "$overlay" > "$tmp/short.txt"
awk '/^<!-- overlay-demo/ { want = 1; next } want && /^```text$/ { on = 1; next } on && /^```$/ { exit } on' "$ROOT/README.md" > "$tmp/readme.txt"
if [[ -s "$tmp/readme.txt" ]] && diff -u "$tmp/short.txt" "$tmp/readme.txt" > "$tmp/diff.txt"; then
    ok "4b. the README shows docs/assets/overlay.txt, without the rows of the core"
else
    bad "4b. the block of the README under overlay-demo differs from docs/assets/overlay.txt" "$(cat "$tmp/diff.txt" 2>/dev/null)"
fi

printf "\n"
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d of %d assertions\n" "$failed" "$((passed + failed))"
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
