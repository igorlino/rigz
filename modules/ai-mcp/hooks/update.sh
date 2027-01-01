#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT

# The optional MCP bundles: report newer releases (a bump is a reviewed edit of data/mcp.json),
# then apply the pins of this rigz to the bundles that are installed.
if ! command -v npm &>/dev/null; then
    hook_exit ok "npm is not installed, so no MCP bundle is"
fi
report_section "rigz update ai-mcp"
hook_say "  → Checking optional MCP bundles ({{run: rigz ai mcp -U -n}}, then -s)..."
try_step_notes "mcp bundle pins" "$BASH" "$RIGZ_MODULE_DIR/mcp.sh" --update-pins --dry-run
try_step "mcp bundle sync" "$BASH" "$RIGZ_MODULE_DIR/mcp.sh" --sync
report_hook_result "the MCP bundles are at their pins"
