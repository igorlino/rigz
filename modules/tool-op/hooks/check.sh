#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "the 1Password CLI has its accounts" \
    "the 1Password CLI is missing or has no account" "rigz tool op -c" \
    "$BASH" "$RIGZ_MODULE_DIR/op.sh" --check
