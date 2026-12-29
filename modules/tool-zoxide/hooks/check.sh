#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "zoxide and its shell hook are there" \
    "zoxide or its shell hook is missing" "rigz setup tool-zoxide" \
    "$BASH" "$RIGZ_MODULE_DIR/zoxide.sh" --check
