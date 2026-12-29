#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

SCRIPT_DIR="$RIGZ_ROOT/modules/ai-launchers"
AGENT_KEY="claude"
AGENT_LABEL="Claude"
AGENT_BIN="claude"
DEFAULT_URL="https://claude.ai/settings/usage"
USAGE_URL="${CLAUDE_USAGE_URL:-$DEFAULT_URL}"

# shellcheck source=modules/ai-launchers/lib/agent-runner.sh
source "$SCRIPT_DIR/lib/agent-runner.sh"
dispatch_agent_cli "$@"
