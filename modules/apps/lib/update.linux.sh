# shellcheck shell=bash
# modules/apps/lib/update.linux.sh: what the update hook of apps does on Linux and WSL2. Homebrew
# formulas and casks, the apps of the Windows host (winget) and the apps from a .deb. SOURCE this
# file; it needs lib/common.sh, lib/report.sh and lib/engine.sh.
# shellcheck source=lib/winget.sh
source "$RIGZ_LIB/winget.sh"
ensure_brew_in_path

# RIGZ_APPS_AUTOCLOSE=1: close running Windows apps that have an upgrade pending, instead of
# leaving them out. RIGZ_APPS_REOPEN=0: leave the closed apps closed.
WINGET_AUTOCLOSE="${RIGZ_APPS_AUTOCLOSE:-$WINGET_AUTOCLOSE}"
WINGET_REOPEN="${RIGZ_APPS_REOPEN:-$WINGET_REOPEN}"

update_gitkraken_if_outdated() {
    local gk_bin="${USER_APPLICATIONS_DIR:-$HOME/Applications}/gitkraken/bin/gitkraken"
    if [[ ! -x "$gk_bin" && -x "/usr/bin/gitkraken" ]]; then
        gk_bin="/usr/bin/gitkraken"
    fi
    if [[ ! -x "$gk_bin" ]]; then
        return 0
    fi
    echo
    echo "==> Checking GitKraken (WSL2 Linux .deb) version..."
    local local_ver="" remote_ver=""
    local_ver="$("$gk_bin" --version 2>/dev/null | tr -d '\r' | tail -n 1 || true)"
    # The version that the catalog pins: an update installs that one, with its sha256 checked.
    remote_ver="$("${RIGZ_BIN:?run this hook through rigz}" pkg version gitkraken -m apps 2>/dev/null || true)"

    if [[ -n "$local_ver" && -n "$remote_ver" ]]; then
        if [[ "$local_ver" == "$remote_ver" ]]; then
            printf "  ✅  GitKraken is up to date (%s)\n" "$local_ver"
        else
            printf "  → Updating GitKraken (%s -> %s)...\n" "$local_ver" "$remote_ver"
            "$RIGZ_BIN" apps install -k gitkraken --force || true
        fi
    else
        echo "  ℹ️  Could not read the pinned GitKraken version; ensuring WSL shim is registered..."
        "$RIGZ_BIN" apps install -k gitkraken || true
    fi
}

# update_apps: the steps of the hook on this system.
update_apps() {
    local winget_bin
    echo "==> Updating Homebrew formulas & casks..."
    if command -v brew &>/dev/null; then
        try_step "brew update" brew update
        try_step "brew upgrade" brew upgrade --no-ask
        try_step "brew upgrade --cask" brew upgrade --cask --greedy --no-ask
        try_step "brew cleanup" brew cleanup
    else
        echo "  ⚠️  Homebrew not installed, skipping."
    fi

    if winget_bin="$(find_winget_bin)"; then
        echo
        echo "==> Updating Windows host apps (winget.exe)..."
        report_tmpfile
        # shellcheck disable=SC2034  # read by lib/winget.sh, which the lint checks in another call
        WINGET_LOG="$REPORT_TMPFILE"
        winget_upgrade_with_preview "$winget_bin"
    fi
    update_gitkraken_if_outdated
}
