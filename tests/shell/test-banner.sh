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

printf "\n"
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d of %d assertions\n" "$failed" "$((passed + failed))"
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
