# shellcheck shell=bash
# modules/apps/lib/data.linux.sh — where an app of the catalog is installed. Sourced by
# modules/apps/lib/backend.sh. Needs: APPS_DIR, USER_APPS_DIR.

# Prints the installed path of bundle $1 (checks APPS_DIR, USER_APPS_DIR, WSL Linux paths, and common Windows host paths).
installed_app_path() {
    local bundle="$1"
    if [[ -e "$APPS_DIR/$bundle" ]]; then
        echo "$APPS_DIR/$bundle"
        return 0
    elif [[ -e "$USER_APPS_DIR/$bundle/bin/$bundle" ]]; then
        echo "$USER_APPS_DIR/$bundle/bin/$bundle"
        return 0
    elif [[ -e "$USER_APPS_DIR/$bundle" ]]; then
        echo "$USER_APPS_DIR/$bundle"
        return 0
    fi
    # If APPS_DIR was explicitly overridden (e.g. unit tests), do not probe host /mnt/c or system /usr/bin paths
    if [[ -n "${APPLICATIONS_DIR:-}${WINDOWS_APPS_DIR:-}" ]]; then
        return 0
    fi
    if [[ "$bundle" != *.exe ]]; then
        if [[ -x "/usr/bin/$bundle" ]]; then
            echo "/usr/bin/$bundle"
            return 0
        elif [[ -x "$HOME/.local/bin/$bundle" ]]; then
            echo "$HOME/.local/bin/$bundle"
            return 0
        fi
        return 0
    fi
    local win_home=""
    win_home="$(resolve_win_home 2>/dev/null || true)"
    local candidates=(
        "/mnt/c/Program Files/Microsoft VS Code/$bundle"
        "/mnt/c/Program Files/Docker/Docker/$bundle"
        "/mnt/c/Program Files/1Password CLI/$bundle"
        "/mnt/c/Program Files/CopyQ/$bundle"
        "/mnt/c/Program Files/CPUID/CPU-Z/$bundle"
        "/mnt/c/Program Files/Foxit Software/Foxit PDF Reader/$bundle"
        "/mnt/c/Program Files (x86)/Foxit Software/Foxit PDF Reader/$bundle"
        "/mnt/c/Program Files/FreeFileSync/$bundle"
        "/mnt/c/Program Files/HandBrake/$bundle"
        "/mnt/c/Program Files/nomacs/bin/$bundle"
        "/mnt/c/Program Files/NordVPN/$bundle"
        "/mnt/c/Program Files/Notepad++/$bundle"
        "/mnt/c/Program Files/paint.net/$bundle"
        "/mnt/c/Program Files/PDFsam Basic/$bundle"
        "/mnt/c/Program Files/PeaZip/$bundle"
        "/mnt/c/Program Files/PowerToys/$bundle"
        "/mnt/c/Program Files/Rainmeter/$bundle"
        "/mnt/c/Program Files/ShareX/$bundle"
        "/mnt/c/Program Files/VideoLAN/VLC/$bundle"
        "/mnt/c/Program Files/VueScan/$bundle"
        "/mnt/c/Program Files/WinMerge/$bundle"
        "/mnt/c/Program Files/XnViewMP/$bundle"
        "/mnt/c/Program Files/Zoom/bin/$bundle"
        "/mnt/c/Program Files/gsudo/Current/$bundle"
        "/mnt/c/Program Files (x86)/gsudo/$bundle"
    )
    if [[ "$bundle" == "GoogleDriveFS.exe" ]]; then
        local gdrive_match
        for gdrive_match in "/mnt/c/Program Files/Google/Drive File Stream"/*/"$bundle"; do
            [[ -e "$gdrive_match" ]] && candidates+=("$gdrive_match")
        done
    fi
    if [[ -n "$win_home" ]]; then
        candidates+=(
            "$win_home/AppData/Local/1Password/app/8/$bundle"
            "$win_home/AppData/Local/Microsoft/WindowsApps/$bundle"
            "$win_home/AppData/Local/Microsoft/WinGet/Links/$bundle"
            "$win_home/AppData/Local/Programs/CopyQ/$bundle"
            "$win_home/AppData/Local/Programs/ExifTool/$bundle"
            "$win_home/AppData/Local/Programs/gsudo/$bundle"
            "$win_home/AppData/Local/Programs/Microsoft VS Code/$bundle"
            "$win_home/AppData/Local/Programs/Obsidian/$bundle"
            "$win_home/AppData/Local/Programs/Responsively-App/$bundle"
            "$win_home/AppData/Local/Programs/ResponsivelyApp/$bundle"
            "$win_home/AppData/Local/Programs/twinkle-tray/$bundle"
            "$win_home/AppData/Local/Programs/WinMerge/$bundle"
            "$win_home/AppData/Local/PowerToys/$bundle"
            "$win_home/AppData/Roaming/Spotify/$bundle"
            "$win_home/AppData/Roaming/Telegram Desktop/$bundle"
            "$win_home/AppData/Roaming/Zoom/bin/$bundle"
        )
    fi
    # Portable winget packages: the Links alias is a Windows symlink WSL cannot stat, so probe the package folder too.
    if [[ -n "$win_home" ]]; then
        local pkg_match
        for pkg_match in "$win_home/AppData/Local/Microsoft/WinGet/Packages"/*/"$bundle"; do
            [[ -e "$pkg_match" ]] && candidates+=("$pkg_match")
        done
    fi
    local c
    for c in "${candidates[@]}"; do
        if [[ -e "$c" ]]; then
            echo "$c"
            return 0
        fi
    done
    if command -v "$bundle" &>/dev/null; then
        command -v "$bundle"
        return 0
    fi
}

is_app_installed() {
    local _source_type="$1" _pkg_id="$2" app_bundle="$3"
    local p
    p="$(installed_app_path "$app_bundle")"
    [[ -n "$p" ]]
}
