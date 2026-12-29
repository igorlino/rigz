#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "eza and its aliases are there" \
    "eza or its aliases are missing" "rigz setup tool-eza" \
    "$BASH" "$RIGZ_MODULE_DIR/eza.sh" --check
