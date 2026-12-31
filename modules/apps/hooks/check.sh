#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# The catalog is about apps with a window. A server, a container and a CI runner have no desktop.
if ! platform_has_desktop; then
    hook_exit ok "this machine has no desktop, so the app catalog is not for it"
fi
# The catalog of Linux holds the apps of a Windows host (winget) and of WSLg. A Linux with a
# desktop of its own has no entry yet, and a Windows app that is missing there is no fault.
if platform_is_linux && ! platform_has_windows_host; then
    hook_exit ok "the app catalog of Linux is for WSL2, and this machine has no Windows host"
fi

# On macOS the catalog is a list to choose from, so a missing app is a note. On WSL2 the check
# also covers the shims of the Windows apps, and a fault there fails.
if platform_is_macos; then
    hook_inform "the curated desktop apps are reported" "${RIGZ_BIN:?run this hook through rigz}" apps check
fi
hook_run "the curated desktop apps are in order" \
    "a curated desktop app needs attention" "rigz apps check" \
    "${RIGZ_BIN:?run this hook through rigz}" apps check
