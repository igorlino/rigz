#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "Go and its bin folder on PATH are there" \
    "Go is missing or its bin folder is not on PATH" "rigz setup tool-go" \
    "$BASH" "$RIGZ_MODULE_DIR/go.sh" --check
