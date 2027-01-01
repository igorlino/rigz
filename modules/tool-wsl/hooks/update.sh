#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# Updates apt packages without apt's long report: one line per upgraded or removed package, and a note
# on packages kept back. Each call runs as root through rigz, which never stops at a password prompt
# when nobody can type.
update_apt() {
    local log line kept
    report_tmpfile
    log="$REPORT_TMPFILE"
    echo "  → apt-get update..."
    try_step "apt-get update" run_logged_to "$log" run_elevated apt-get update -q
    echo "  → apt-get upgrade (can take a few minutes)..."
    # try_step records a failure and returns 0, so compare the count of failures to know.
    local nfail
    nfail="$(report_failure_count)"
    try_step "apt-get upgrade" run_logged_to "$log" run_elevated env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -q
    if [[ "$(report_failure_count)" -eq "$nfail" ]]; then
        local upgraded_any=0
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            upgraded_any=1
            printf "  ⬆️   %s\n" "$line"
            note_upgraded "$line"
        done < <(sed -nE 's/^Unpacking ([^ :]+)(:[^ ]+)? \(([^)]+)\) over \(([^)]+)\).*/\1 \4 \3/p' "$log" \
            | awk '{ printf "%-24s %s -> %s\n", "apt/" $1, $2, $3 }')
        [[ "$upgraded_any" -eq 1 ]] || echo "  ✅  apt packages are up to date"
        kept="$(awk '/kept back:/ { on = 1; next } on && /^  / { printf "%s ", $0; next } { on = 0 }' "$log" | tr -s ' ' | sed 's/^ //; s/ $//')"
        if [[ -n "$kept" ]]; then
            echo "  ℹ️  apt kept back: $kept (usually a phased rollout that a later run installs; nothing to do)"
        fi
    fi
    echo "  → apt-get autoremove..."
    nfail="$(report_failure_count)"
    try_step "apt-get autoremove" run_logged_to "$log" run_elevated env DEBIAN_FRONTEND=noninteractive apt-get autoremove -y -q
    if [[ "$(report_failure_count)" -eq "$nfail" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            printf "  🗑️   %s\n" "$line"
            note_upgraded "$line"
        done < <(sed -nE 's/^Removing ([^ :]+)(:[^ ]+)? \(([^)]+)\).*/\1 \3/p' "$log" | awk '{ printf "%-24s %s removed\n", "apt/" $1, $2 }')
    fi
}

# The packages of Ubuntu, then the report of the WSL2 settings.
report_section "rigz update tool-wsl"
echo "==> Updating Ubuntu / WSL software (apt)..."
if ! command -v apt-get &>/dev/null; then
    echo "  ℹ️  apt-get not found, skipping."
elif elevation_ready; then
    update_apt
else
    hook_say "  ℹ️  apt needs a sudo password and nobody typed it: skipping apt (run in a terminal: {{run: rigz update tool-wsl}})."
    note_skipped "apt: sudo needs a password and nobody typed it (run in a terminal: {{run: rigz update tool-wsl}})"
fi
"$BASH" "$RIGZ_MODULE_DIR/wsl.sh" --check || true
report_hook_result "the packages of Ubuntu are up to date"
