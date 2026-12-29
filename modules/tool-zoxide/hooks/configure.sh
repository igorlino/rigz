#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# The install hook brings the tool; this hook writes its shell lines.
hook_run "the zoxide shell hook is set" \
    "the zoxide shell hook could not be set" "rigz tool zoxide -a" \
    "$BASH" "$RIGZ_MODULE_DIR/zoxide.sh" --aliases
