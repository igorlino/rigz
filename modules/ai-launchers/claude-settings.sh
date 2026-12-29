#!/usr/bin/env bash
# Seed ~/.claude/settings.json defaults: no Co-Authored-By trailer, PR footer, or session URL.
# Never overwrites an existing "attribution" block.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"

if ! command -v jq &>/dev/null; then
    echo "  ⚠️   jq missing; skipped Claude attribution setting"
    exit 0
fi

mkdir -p "$(dirname "$CFG")"
[[ -f "$CFG" ]] || echo '{}' >"$CFG"

if ! jq -e . "$CFG" &>/dev/null; then
    echo "  ⚠️   $CFG is not valid JSON; left untouched"
    exit 0
fi

if jq -e 'has("attribution")' "$CFG" &>/dev/null; then
    echo "  ✅  Claude attribution already set in $CFG"
    exit 0
fi

tmp="$(mktemp)"
jq '. + {attribution: {commit: "", pr: "", sessionUrl: false}}' "$CFG" >"$tmp"
cat "$tmp" >"$CFG"
rm -f "$tmp"
echo "  ✅  Claude attribution disabled in $CFG (no Co-Authored-By trailer or PR footer)"
