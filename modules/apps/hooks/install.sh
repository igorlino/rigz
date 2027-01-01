#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"
# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

# On macOS the catalog is a list to choose from, and a Linux without a Windows host has no entry
# of its own: setup installs no app there. On WSL2 the check counts a missing core app of the
# Windows host as a fault, so this hook installs the core apps: what the check calls a fault,
# setup repairs. An optional app stays a choice (rigz apps install -k <app>).
if ! platform_is_linux || ! platform_has_windows_host; then
    hook_exit ok "setup installs no app on this machine; choose from the catalog with: {{run: rigz apps list}}"
fi
hook_run "the core apps of the Windows host are installed" \
    "a core app of the Windows host is not installed" "rigz apps install" \
    "${RIGZ_BIN:?run this hook through rigz}" apps install
