#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"

# Removes the shims that rigz wrote. The agent CLIs and their settings stay.
shell_shims_remove
echo "  ✅  Removed the s-*, sbx-* and dc-* shims that rigz wrote from $(shell_shim_dir)"
hook_exit ok "the shims that rigz wrote are removed; the agent CLIs stay"
