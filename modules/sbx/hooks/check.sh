#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# The microVM tier is optional: a machine without Docker keeps the s-* launchers. This check says
# whether the sbx CLI is there; rigz sbx doctor checks the sandboxes themselves.
platform_is_linux && ensure_brew_in_path

if command -v sbx &>/dev/null; then
    printf "  ✅  %-12s (%s)\n" "sbx" "$(command -v sbx)"
    hook_exit ok "the sbx CLI is installed (check the sandboxes: {{run: rigz sbx doctor}})"
fi
printf "  ℹ️   %-12s optional, needed only for the sbx-* shims (run: %s)\n" "sbx" "$(sbx_install_hint)"
hook_exit ok "the sbx CLI is not installed; only the sbx-* shims need it"
