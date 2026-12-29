#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command.
hook_run "git signs and connects through the 1Password agent" \
    "git or SSH is not set for the 1Password agent" "rigz setup tool-git" \
    "$BASH" "$RIGZ_MODULE_DIR/git.sh" --check
