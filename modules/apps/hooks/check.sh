#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# On macOS the catalog is a list to choose from, so a missing app is a note. On WSL2 the check
# also covers the shims of the Windows apps, and a fault there fails.
if platform_is_macos; then
    hook_inform "the curated desktop apps are reported" "${RIGZ_BIN:?run this hook through rigz}" apps check
fi
hook_run "the curated desktop apps are in order" \
    "a curated desktop app needs attention" "rigz apps check" \
    "${RIGZ_BIN:?run this hook through rigz}" apps check
