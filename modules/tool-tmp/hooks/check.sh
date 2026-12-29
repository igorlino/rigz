#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "the temporary folders are in order" \
    "a temporary folder needs attention" "rigz tool tmp -c" \
    "$BASH" "$RIGZ_MODULE_DIR/tmp.sh" --check
