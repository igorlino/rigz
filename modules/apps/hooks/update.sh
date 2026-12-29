#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
# shellcheck source=lib/pkgdiff.sh
source "$RIGZ_LIB/pkgdiff.sh"
trap 'report_cleanup' EXIT

# Homebrew ask mode is the default; never prompt during an unattended update.
export HOMEBREW_NO_ASK=1
# Hints and the list of new formulae add lines to every run without telling what was updated; a
# value of the user wins.
export HOMEBREW_NO_ENV_HINTS="${HOMEBREW_NO_ENV_HINTS:-1}"
export HOMEBREW_NO_UPDATE_REPORT_NEW="${HOMEBREW_NO_UPDATE_REPORT_NEW:-1}"

# The update of the apps: Homebrew formulas and casks, then the app sources of this system (the
# Mac App Store and GitHub releases on macOS; winget on the Windows host and .deb files on WSL2).
# RIGZ_APPS_AUTOCLOSE=1 quits running apps that have an upgrade pending and reopens them after it;
# RIGZ_APPS_REOPEN=0 leaves them closed.
# shellcheck source=/dev/null
source "$RIGZ_MODULE_DIR/lib/update.$(platform_os).sh"

# The whole run is in one function, called on the last line: bash reads a script piece by piece
# while it runs, so an edit of this file during a long update would otherwise make it resume
# in the middle of a statement.
main() {
    local brew_before
    report_section "rigz update apps"
    brew_before="$(brew_versions)"
    update_apps
    note_brew_upgrades "$brew_before" "$(brew_versions)"
    report_hook_result "the packages and the apps are up to date"
}

# report_hook_result ends the process inside main, so bash reads nothing after this line.
main "$@"
