#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT

# Lists the macOS software updates. Installing one can restart the Mac, so that stays a step
# that a person starts.
report_section "rigz update tool-macos"
echo "==> Checking macOS software updates..."
sw_list="$(softwareupdate --list 2>&1 || true)"
sw_titles="$(sed -nE 's/^[[:space:]]*Title: ([^,]+), Version: ([^,]+).*/\1 \2/p' <<<"$sw_list")"
if [[ -n "$sw_titles" ]]; then
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        echo "  ⬆️   $line"
        note_action "macOS update available: $line (install: {{run: sudo softwareupdate --install --all}})"
    done <<<"$sw_titles"
elif grep -qi "No new software available" <<<"$sw_list"; then
    echo "  ✅  macOS is up to date"
else
    printf '%s\n' "$sw_list"
fi
report_hook_result "macOS is up to date"
