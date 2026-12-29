#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT

# The installed VS Code extensions.
report_section "rigz update tool-vscode"
report_tmpfile
vscode_out="$REPORT_TMPFILE"
try_step "VS Code extensions" run_tee "$vscode_out" "$BASH" "$RIGZ_MODULE_DIR/vscode.sh" --update
while IFS=$'\t' read -r ext ver; do
    [[ -n "$ext" ]] && note_upgraded "$(printf '%-24s -> %s' "vscode/$ext" "$ver")"
done < <(sed -nE "s/.*Extension '([^']+)' v([^ ]+) was successfully (updated|installed).*/\1\t\2/p" "$vscode_out")
report_hook_result "the VS Code extensions are up to date"
