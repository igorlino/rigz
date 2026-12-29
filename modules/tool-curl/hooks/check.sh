#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "curl verifies TLS with the trust of the system" \
    "curl is not safe to use as it is" "rigz tool curl -i" \
    "$BASH" "$RIGZ_MODULE_DIR/curl.sh" --check
