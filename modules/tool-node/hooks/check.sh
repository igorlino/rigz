#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "nvm and Node.js LTS are there" \
    "nvm or Node.js is missing" "rigz setup tool-node" \
    "$BASH" "$RIGZ_MODULE_DIR/node.sh" --check
