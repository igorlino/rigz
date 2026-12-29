#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

SCRIPT_DIR="$RIGZ_ROOT/modules/ai-launchers"
AGENT_KEY="copilot"
AGENT_LABEL="GitHub Copilot"
AGENT_BIN="copilot"
DEFAULT_URL="https://github.com/settings/copilot/features"
USAGE_URL="${COPILOT_USAGE_URL:-$DEFAULT_URL}"

# shellcheck source=modules/ai-launchers/lib/agent-runner.sh
source "$SCRIPT_DIR/lib/agent-runner.sh"
dispatch_agent_cli "$@"
