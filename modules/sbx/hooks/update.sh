#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT

# Reports newer versions of the tools that the sandbox kit pins. A bump edits the kit and builds
# the image again, so it stays a step that a person starts: rigz sbx build -u.
if ! command -v sbx &>/dev/null; then
    hook_exit ok "the sbx CLI is not installed"
fi
report_section "rigz update sbx"
hook_say "  → Checking pinned Docker Sandbox tool versions ({{run: rigz sbx build -u -n}})..."
try_step_notes "sbx kit pins" "$BASH" "$RIGZ_MODULE_DIR/build.sh" --update-pins --dry-run
report_hook_result "the pins of the sandbox kit are current"
