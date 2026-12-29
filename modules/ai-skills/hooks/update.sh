#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT

# The bundled and the external skills, installed again so that each is the version of this rigz.
report_section "rigz update ai-skills"
echo "==> Syncing bundled and external agent skills..."
try_step "skills sync" run_compact "Skills synced" "rigz ai skills -c" "$BASH" "$RIGZ_MODULE_DIR/skills.sh" --install
report_hook_result "the skills are in sync"
