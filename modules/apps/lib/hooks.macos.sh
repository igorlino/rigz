# shellcheck shell=bash
# modules/apps/lib/hooks.macos.sh — per-app hooks declared in modules/apps/data/apps.macos.json ("hooks": {"install"|"uninstall"|"check": "<id>"}).
# Hook id "foo-bar" maps to function hook_foo_bar_<phase> "<app path>" "<dry_run>".
# "check" hooks print a note (e.g. " [3 Quick Actions]") to stdout; the others print progress.
# Sourced by modules/apps/lib/backend.sh.

# run_hook <key> <phase> <app path> [dry_run]: no-op when the app declares no hook for the phase.
run_hook() {
    local key="$1" phase="$2" app_path="$3" dry_run="${4:-false}" id fn
    id="$(app_hook "$key" "$phase")"
    [[ -z "$id" ]] && return 0
    fn="hook_${id//-/_}_${phase}"
    if ! declare -F "$fn" >/dev/null; then
        printf "  ❌  %s: hook '%s' has no %s handler\n" "$key" "$id" "$phase" >&2
        return 1
    fi
    "$fn" "$app_path" "$dry_run"
}

hook_peazip_quick_actions_install() {
    local app_path="$1" dry_run="${2:-false}"
    local services_dir="${SERVICES_DIR:-$HOME/Library/Services}"
    local pbs_domain="${PBS_DOMAIN:-pbs}"
    local menu_src="$app_path/Contents/Resources/share/batch/macOS service menus"

    local core_workflows=(
        "PeaZip, add to archive.workflow"
        "PeaZip, extract here (smart new folder).workflow"
        "PeaZip, extract to Documents.workflow"
        "PeaZip, extract to Downloads.workflow"
        "PeaZip, extract....workflow"
        "PeaZip, open file or folder.workflow"
    )

    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] xattr -dr com.apple.quarantine %q\n" "$app_path"
        printf "  [dry-run] cp -R %q/*.workflow %q/ && xattr -dr com.apple.quarantine %q/PeaZip*.workflow && /System/Library/CoreServices/pbs -update\n" \
            "$menu_src" "$services_dir" "$services_dir"
        printf "  [dry-run] defaults write %s NSServicesStatus -dict-add '\"(null) - <workflow> - runWorkflowAsService\"' (enable in Finder Quick Actions)\n" "$pbs_domain"
        return 0
    fi

    echo "  → Removing Gatekeeper quarantine from $app_path..."
    xattr -dr com.apple.quarantine "$app_path" 2>/dev/null || true

    mkdir -p "$services_dir"
    local installed_wf=0
    if [[ -d "$menu_src" ]]; then
        for wf in "${core_workflows[@]}"; do
            if [[ -d "$menu_src/$wf" ]]; then
                rm -rf "${services_dir:?}/$wf"
                cp -R "$menu_src/$wf" "$services_dir/$wf"
                installed_wf=$((installed_wf + 1))
            fi
        done
        if [[ "$installed_wf" -eq 0 ]]; then
            shopt -s nullglob
            for wf_path in "$menu_src"/*.workflow; do
                local wf_name
                wf_name="$(basename "$wf_path")"
                if [[ ! -d "$services_dir/$wf_name" ]]; then
                    cp -R "$wf_path" "$services_dir/$wf_name"
                    installed_wf=$((installed_wf + 1))
                fi
            done
            shopt -u nullglob
        fi
    fi

    shopt -s nullglob
    local existing_wfs=("$services_dir/PeaZip"*.workflow)
    shopt -u nullglob
    if [[ ${#existing_wfs[@]} -gt 0 ]]; then
        xattr -dr com.apple.quarantine "${existing_wfs[@]}" 2>/dev/null || true
    fi

    # Workflows copied into ~/Library/Services start disabled in Finder; enabling them
    # writes the same pbs NSServicesStatus entry as Quick Actions > Customize… does.
    # XML value keeps booleans typed; old-style plist syntax stores "1" strings Finder ignores.
    local wf_path wf_menu
    for wf_path in "${existing_wfs[@]}"; do
        wf_menu="$(basename "$wf_path" .workflow)"
        defaults write "$pbs_domain" NSServicesStatus -dict-add "\"(null) - ${wf_menu} - runWorkflowAsService\"" \
            '<dict><key>presentation_modes</key><dict><key>ContextMenu</key><true/><key>FinderPreview</key><true/><key>ServicesMenu</key><true/><key>TouchBar</key><false/></dict></dict>' \
            2>/dev/null || true
    done

    if [[ -x "/System/Library/CoreServices/pbs" ]]; then
        /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
    fi
    printf "  ✅  Configured PeaZip Finder Quick Actions in %s (%d active)\n" "${services_dir/#$HOME/\~}" "${#existing_wfs[@]}"
}

# Removes the copied PeaZip Quick Action workflows. pbs NSServicesStatus entries are left; they are inert without the workflow.
hook_peazip_quick_actions_uninstall() {
    local dry_run="${2:-false}"
    local services_dir="${SERVICES_DIR:-$HOME/Library/Services}"
    local wfs

    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] rm -rf %q/PeaZip*.workflow && /System/Library/CoreServices/pbs -update\n" "$services_dir"
        return 0
    fi

    shopt -s nullglob
    wfs=("$services_dir"/PeaZip*.workflow)
    shopt -u nullglob
    [[ ${#wfs[@]} -eq 0 ]] && return 0
    rm -rf "${wfs[@]}"
    if [[ -x "/System/Library/CoreServices/pbs" ]]; then
        /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
    fi
    printf "  ✅  Removed %d PeaZip Quick Actions from %s\n" "${#wfs[@]}" "${services_dir/#$HOME/\~}"
}

hook_peazip_quick_actions_check() {
    local services_dir="${SERVICES_DIR:-$HOME/Library/Services}"
    local wfs
    shopt -s nullglob
    wfs=("$services_dir"/PeaZip*.workflow)
    shopt -u nullglob
    if [[ ${#wfs[@]} -gt 0 ]]; then
        printf " [%d Quick Actions in ~/Library/Services]" "${#wfs[@]}"
    else
        printf " [Quick Actions missing — run: rigz apps install -k peazip -f]"
    fi
}

hook_rectangle_launch_at_login_install() {
    local app_path="$1" dry_run="${2:-false}"
    local rect_domain="${RECTANGLE_DOMAIN:-com.knollsoft.Rectangle}"

    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] defaults write %s launchOnLogin -bool true && open -g %q\n" "$rect_domain" "$app_path"
        return 0
    fi

    # Rectangle registers itself (SMAppService) at startup only when its launchOnLogin default is set;
    # a fresh cask install never sets it, so "Launch on login" stays off until toggled in Settings.
    defaults write "$rect_domain" launchOnLogin -bool true 2>/dev/null || true
    if [[ -z "${RECTANGLE_NO_LAUNCH:-}" && -d "$app_path" ]]; then
        open -g "$app_path" 2>/dev/null || true
    fi
    printf "  ✅  Enabled Rectangle launch at login\n"
}
