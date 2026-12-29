#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# This check informs: what it finds is optional, so it never fails the run.
hook_inform "Chrome and its extensions are reported" "$BASH" "$RIGZ_MODULE_DIR/chrome.sh" --check
