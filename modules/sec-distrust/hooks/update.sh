#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# An update of macOS can put the compromised eMudhra roots back in /etc/ssl/cert.pem. This hook
# changes nothing: it says when the distrust must run again.
if ! platform_is_macos; then
    hook_exit ok "nothing to refresh on this system"
fi
if RIGZ_SKIP_LIVE_TLS=1 "$BASH" "$RIGZ_MODULE_DIR/distrust.sh" --check >/dev/null 2>&1; then
    hook_exit ok "the compromised roots are not trusted"
fi
hook_say "  ⚠️  eMudhra CA distrust incomplete (a macOS update may have reset /etc/ssl/cert.pem); run: {{run: rigz sec distrust}}"
hook_note "review: eMudhra CA distrust incomplete (a macOS update may have reset /etc/ssl/cert.pem)"
hook_exit ok "the distrust is incomplete; run: {{run: rigz sec distrust}}"
