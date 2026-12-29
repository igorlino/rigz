#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The one audit that belongs to a health check: TLS trust and the compromised eMudhra roots.
# The other audits read a repository and run on request (rigz sec audit).
echo "==> Checking TLS trust (eMudhra CA compromise)..."
hook_run "TLS verification is on, and the compromised roots are not trusted" \
    "a TLS bypass is set, or a compromised root is still trusted" "rigz sec distrust, then: rigz sec audit -t" \
    "$BASH" "$RIGZ_MODULE_DIR/audit.sh" -t
