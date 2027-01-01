# shellcheck shell=bash
# modules/apps/lib/update.macos.sh: what the update hook of apps does on macOS. Homebrew formulas
# and casks, the Mac App Store and the apps from a GitHub release. SOURCE this file; it needs
# lib/common.sh, lib/report.sh and lib/engine.sh.

# RIGZ_APPS_AUTOCLOSE=1: quit running casks that have an upgrade pending, instead of leaving them out.
CASK_AUTOCLOSE="${RIGZ_APPS_AUTOCLOSE:-0}"
# RIGZ_APPS_REOPEN=0: leave the apps that were quit closed.
CASK_REOPEN="${RIGZ_APPS_REOPEN:-1}"
# Apps that were quit, to reopen after the upgrade: "<key>\t<bundle>".
CASK_CLOSED=()

update_peazip_if_outdated() {
    local app_plist="${APPLICATIONS_DIR:-/Applications}/PeaZip.app/Contents/Info.plist"
    if [[ ! -f "$app_plist" ]]; then
        return 0
    fi
    echo
    echo "==> Checking PeaZip (pinned disk image) version..."
    local local_ver="" remote_tag=""
    local_ver="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app_plist" 2>/dev/null || true)"
    # The version that the catalog pins: an update installs that one, with its sha256 checked.
    remote_tag="$("${RIGZ_BIN:?run this hook through rigz}" pkg version peazip -m apps 2>/dev/null || true)"

    if [[ -n "$local_ver" && -n "$remote_tag" ]]; then
        if [[ "$local_ver" == "$remote_tag" ]]; then
            printf "  ✅  PeaZip is up to date (%s)\n" "$local_ver"
        else
            printf "  → Updating PeaZip (%s -> %s) and refreshing Finder Quick Actions...\n" "$local_ver" "$remote_tag"
            "$RIGZ_BIN" apps install -k peazip --force || true
        fi
    else
        echo "  ℹ️  Could not read the pinned PeaZip version; ensuring Finder Quick Actions are registered..."
        "$RIGZ_BIN" apps install -k peazip || true
    fi
}

# Preview pending Mac App Store updates (count, size, rough time) and ask before running `mas upgrade`.
# Sizes come from the iTunes lookup API and are full app sizes (upper bound; App Store downloads may be smaller deltas).
# Time assumes RIGZ_MAS_MBPS (default 100 Mbit/s). mas 7 upgrades through sudo, asked at the start
# of the run by rigz; without it the upgrade is skipped. $1 is the `mas outdated` list read at the start.
mas_upgrade_with_preview() {
    local outdated="$1"
    if [[ -z "$outdated" ]]; then
        echo "  ✅  No Mac App Store updates pending."
        return 0
    fi
    local count total=0 id line bytes
    count="$(printf '%s\n' "$outdated" | grep -c .)"
    echo "  $count Mac App Store update(s) pending:"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        id="${line%% *}"
        bytes="$(curl -fsS --max-time 10 "https://itunes.apple.com/lookup?id=${id}" 2>/dev/null | jq -r '.results[0].fileSizeBytes // empty' 2>/dev/null || true)"
        if [[ "$bytes" =~ ^[0-9]+$ ]]; then
            total=$((total + bytes))
            printf "    - %s  [up to %s MB]\n" "$(printf '%s' "$line" | sed -E 's/^[0-9]+ +//; s/ +/ /g')" "$((bytes / 1048576))"
        else
            printf "    - %s  [size unknown]\n" "$(printf '%s' "$line" | sed -E 's/^[0-9]+ +//; s/ +/ /g')"
        fi
    done <<<"$outdated"
    local mbps="${RIGZ_MAS_MBPS:-100}" mins
    mins=$(( (total * 8 / (mbps * 1000000) + 59) / 60 ))
    printf "  Total: up to %s MB, about %s min download at %s Mbit/s (plus install time).\n" "$((total / 1048576))" "$mins" "$mbps"
    if ! elevation_ready; then
        # mas 7 upgrades through sudo, and nobody typed the password at the start of the run.
        hook_say "  ⏭️   Skipping Mac App Store updates: mas needs sudo. Run in a terminal: {{run: rigz update apps}}"
        note_skipped "Mac App Store (mas): sudo needs a password and nobody typed it (run in a terminal: {{run: rigz update apps}})"
        return 0
    fi
    if [[ -t 0 && -t 1 ]]; then
        local answer=""
        read -r -p "  Update Mac App Store apps now? [Y/n] " answer || true
        if [[ "$answer" =~ ^[Nn] ]]; then
            hook_say "  Skipping Mac App Store updates (run later: {{run: rigz update apps}})."
            note_skipped "Mac App Store: declined (run: {{run: rigz update apps}})"
            return 0
        fi
    fi
    # mas fails for apps the signed-in Apple account did not purchase (e.g. iMovie).
    try_step "mas upgrade (app not purchased by the signed-in Apple account?)" mas upgrade
    # mas can exit 0 without upgrading: an app that is no longer listed as outdated is the evidence.
    local after
    after="$(mas outdated 2>/dev/null || true)"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        id="${line%% *}"
        if grep -q "^$id " <<<"$after"; then
            note_failure "Mac App Store: $(sed -E 's/^[0-9]+ +//; s/ +/ /g' <<<"$line") is still outdated" "rigz update apps"
        else
            note_upgraded "$(sed -E 's/^[0-9]+ +//; s/ +/ /g' <<<"$line")"
        fi
    done <<<"$outdated"
}

# Succeeds when app bundle $1 (running as PIDs $2) hosts the terminal this shell runs in: quitting it
# would end the update. Inside tmux the app is no ancestor of the shell, so its bundle id is also
# compared with the one macOS puts in the environment of everything the app starts.
app_hosts_this_shell() {
    local bid
    pids_host_this_shell "$2" && return 0
    [[ -n "${__CFBundleIdentifier:-}" ]] || return 1
    bid="$(app_bundle_id "$1")"
    [[ "$bid" == "$__CFBundleIdentifier" ]]
}

# Prints where app bundle $1 (e.g. Ghostty.app) is installed: /Applications, else ~/Applications.
cask_app_path() {
    local app="${APPLICATIONS_DIR:-/Applications}/$1"
    [[ -d "$app" ]] || app="${USER_APPLICATIONS_DIR:-$HOME/Applications}/$1"
    printf '%s\n' "$app"
}

# Reopens the apps in CASK_CLOSED, whether their upgrade worked or not, in the background so they do
# not take the focus. Skips one that runs again already. An app that does not come back goes to the
# summary. OPEN_BIN overrides open (tests).
reopen_casks() {
    local entry key bundle app i left=""
    for entry in ${CASK_CLOSED[@]+"${CASK_CLOSED[@]}"}; do
        IFS=$'\t' read -r key bundle <<<"$entry"
        if [[ "$CASK_REOPEN" -ne 1 ]]; then
            left+="${left:+, }$key"
            continue
        fi
        app="$(cask_app_path "$bundle")"
        if [[ -n "$(app_pids "$app")" ]]; then
            printf "  ✅  %s runs again already\n" "$key"
            continue
        fi
        "${OPEN_BIN:-open}" -g "$app" </dev/null >/dev/null 2>&1 || true
        for ((i = 0; i < QUIT_WAIT_SECONDS * 4; i++)); do
            [[ -n "$(app_pids "$app")" ]] && break
            sleep 0.25
        done
        if [[ -n "$(app_pids "$app")" ]]; then
            printf "  ✅  Reopened %s\n" "$key"
        else
            printf "  ⚠️  Could not reopen %s\n" "$key"
            note_action "could not reopen $key after the upgrade (open it yourself: $app)"
        fi
    done
    [[ -n "$left" ]] && note_action "quit for the upgrade: $left (open them again)"
    CASK_CLOSED=()
    return 0
}

# Upgrades the outdated casks (greedy: also those that update themselves), except catalog apps that
# are running: brew would replace the files of a running app, which can fail halfway or leave the app
# running on files that changed under it. Names the apps left out; they upgrade on the next run. With
# CASK_AUTOCLOSE=1 the running apps are quit first (after a prompt in a terminal) and reopened at the
# end, except the app that hosts this shell.
upgrade_casks() {
    local outdated key pkg bundle app pids left="" left_pkgs="" hosts="" closing="" close=() entry answer="" cask keep=()
    outdated="$(brew outdated --cask --greedy --quiet 2>/dev/null || true)"
    if [[ -z "$outdated" ]]; then
        echo "  ✅  No casks to upgrade."
        return 0
    fi
    if command -v jq &>/dev/null; then
        while IFS=$'\t' read -r key pkg bundle; do
            grep -qxF -- "$pkg" <<<"$outdated" || continue
            app="$(cask_app_path "$bundle")"
            pids="$(app_pids "$app")"
            [[ -n "$pids" ]] || continue
            if [[ "$CASK_AUTOCLOSE" -eq 1 ]]; then
                if ! app_hosts_this_shell "$app" "$pids"; then
                    closing+="${closing:+, }$key ($bundle)"
                    close+=("$key"$'\t'"$pkg"$'\t'"$bundle")
                    continue
                fi
                hosts+="${hosts:+, }$key ($bundle)"
            else
                left+="${left:+, }$key ($bundle)"
            fi
            left_pkgs+="$pkg"$'\n'
        done < <(jq -r '.[] | select(.source == "cask") | [.key, .package, .bundle] | @tsv' "${APPS_JSON_PATH:-$RIGZ_MODULE_DIR/data/apps.macos.json}")
    fi
    if [[ -n "$closing" && -t 0 && -t 1 ]]; then
        printf "  ⚠️  Running, with an upgrade pending: %s\n" "$closing"
        read -r -p "  Quit them for the upgrade now? Unsaved work in them is lost. [Y/n] " answer || true
        if [[ "$answer" =~ ^[Nn] ]]; then
            left="$closing"
            for entry in "${close[@]}"; do
                IFS=$'\t' read -r key pkg bundle <<<"$entry"
                left_pkgs+="$pkg"$'\n'
            done
            close=()
        fi
    fi
    if [[ -n "$left" ]]; then
        hook_say "  ⚠️  Left out while running: $left. Quit them, then run: {{run: rigz update apps}} (or let rigz quit them: {{run: RIGZ_APPS_AUTOCLOSE=1 rigz update apps}})"
        note_action "casks left out while running: $left (quit them, then run: {{run: rigz update apps}}; or let rigz quit them: {{run: RIGZ_APPS_AUTOCLOSE=1 rigz update apps}})"
    fi
    if [[ -n "$hosts" ]]; then
        printf "  ⚠️  Left out, since this shell runs inside it: %s\n" "$hosts"
        note_action "casks left out: $hosts, since this shell runs inside it (run from another terminal app: {{run: RIGZ_APPS_AUTOCLOSE=1 rigz update apps}})"
    fi
    for entry in ${close[@]+"${close[@]}"}; do
        IFS=$'\t' read -r key pkg bundle <<<"$entry"
        if quit_app "$key" "$(cask_app_path "$bundle")"; then
            CASK_CLOSED+=("$key"$'\t'"$bundle")
        else
            note_action "cask left out: $key could not be quit (quit it, then run: {{run: rigz update apps}})"
            left_pkgs+="$pkg"$'\n'
        fi
    done
    while IFS= read -r cask; do
        [[ -n "$cask" ]] || continue
        grep -qxF -- "$cask" <<<"$left_pkgs" || keep+=("$cask")
    done <<<"$outdated"
    if [[ ${#keep[@]} -eq 0 ]]; then
        echo "  ℹ️  No other casks to upgrade."
        return 0
    fi
    try_step "brew upgrade --cask" brew upgrade --cask --greedy --no-ask "${keep[@]}"
    reopen_casks
}

# update_apps: the steps of the hook on this system.
update_apps() {
    # mas upgrades through sudo: read the pending App Store updates before the long steps.
    local mas_outdated=""
    if command -v mas &>/dev/null; then
        mas_outdated="$(mas outdated 2>/dev/null || true)"
    fi

    echo "==> Updating Homebrew formulas and casks..."
    if command -v brew &>/dev/null; then
        try_step "brew update" brew update
        # --formula: a plain `brew upgrade` also upgrades casks, before upgrade_casks can leave running apps out.
        try_step "brew upgrade" brew upgrade --formula --no-ask
        upgrade_casks
        try_step "brew cleanup" brew cleanup
    else
        echo "  ⚠️  Homebrew not installed, skipping."
    fi

    echo
    echo "==> Updating Mac App Store apps (mas)..."
    if command -v mas &>/dev/null; then
        mas_upgrade_with_preview "$mas_outdated"
    else
        echo "  ℹ️  mas CLI not installed, skipping Mac App Store updates."
    fi

    update_peazip_if_outdated
}
