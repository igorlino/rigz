#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

SCRIPT_DIR="$RIGZ_ROOT/modules/ai-launchers"
AGENT_KEY="codex"
AGENT_LABEL="OpenAI Codex"
AGENT_BIN="codex"
DEFAULT_URL="https://chatgpt.com/codex"
USAGE_URL="${CODEX_USAGE_URL:-$DEFAULT_URL}"

# shellcheck source=modules/ai-launchers/lib/agent-runner.sh
source "$SCRIPT_DIR/lib/agent-runner.sh"
dispatch_agent_cli "$@"
