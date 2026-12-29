#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

SCRIPT_DIR="$RIGZ_ROOT/modules/ai-launchers"
AGENT_KEY="agy"
AGENT_LABEL="Antigravity"
AGENT_BIN="agy"
if ! command -v "$AGENT_BIN" &>/dev/null && command -v antigravity &>/dev/null; then
    AGENT_BIN="antigravity"
fi
DEFAULT_URL="https://aistudio.google.com/app/plan_information"
USAGE_URL="${AGY_USAGE_URL:-${ANTIGRAVITY_USAGE_URL:-$DEFAULT_URL}}"

# shellcheck source=modules/ai-launchers/lib/agent-runner.sh
source "$SCRIPT_DIR/lib/agent-runner.sh"
dispatch_agent_cli "$@"
