# shellcheck shell=bash
# modules/apps/lib/sources.macos.sh — install/uninstall per catalog source (cask | dmg | mas). Sourced by modules/apps/lib/backend.sh.
# Needs: APPS_DIR, data.sh, hooks.sh, defaults.sh, lib/common.sh (app_pids, quit_app).

# Exit status of an install or uninstall that was refused because the app is running: 4, the
# code of rigz for "the state does not allow it". Mac App Store apps that wait for a person are 3.
APP_RUNNING_RC=4
# true when -Q asked to quit a running app instead of refusing.
QUIT_RUNNING="${QUIT_RUNNING:-false}"
# Keys of the apps refused because they were running; cmd_install and cmd_uninstall report them.
RUNNING_REFUSED=""

# Stops an install -f or uninstall ($3) of app $1 (bundle at $2) while the app runs. Replacing or
# deleting a running app's files leaves it running on files that change under it, and brew may fail
# halfway or leave a half-copied bundle. With -Q (or a yes at the prompt in a terminal) the app is
# quit first; otherwise the call returns APP_RUNNING_RC. A dry run ($4) only reports. An app that
# hosts this shell (Ghostty, the VS Code terminal) is never quit from inside itself.
ensure_not_running() {
    local key="$1" app="$2" action="$3" dry_run="${4:-false}" pids retry="" answer=""
    pids="$(app_pids "$app")"
    [[ -z "$pids" ]] && return 0
    [[ "$action" == install ]] && retry=" -f"
    if pids_host_this_shell "$pids"; then
        if [[ "$dry_run" == "true" ]]; then
            printf "  [dry-run] %s is running (PID %s) and hosts this shell: the real run must start from another terminal\n" "$key" "$pids"
            return 0
        fi
        printf "  ❌  %s is running (PID %s), and this shell runs inside it: run 'rigz apps %s -k %s%s -Q' from another terminal app\n" \
            "$key" "$pids" "$action" "$key" "$retry" >&2
        RUNNING_REFUSED="${RUNNING_REFUSED:+$RUNNING_REFUSED }$key"
        return "$APP_RUNNING_RC"
    fi
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] %s is running (PID %s): the real run refuses unless -Q quits it first\n" "$key" "$pids"
        return 0
    fi
    if [[ "$QUIT_RUNNING" != "true" && -t 0 && -t 1 ]]; then
        read -r -p "  $key is running (PID $pids). Quit it now? Unsaved work in it is lost. [y/N] " answer || true
        [[ "$answer" =~ ^[Yy] ]] && QUIT_RUNNING="true"
    fi
    if [[ "$QUIT_RUNNING" != "true" ]]; then
        printf "  ❌  %s is running (PID %s): quit it, or let rigz quit it: rigz apps %s -k %s%s -Q\n" \
            "$key" "$pids" "$action" "$key" "$retry" >&2
        RUNNING_REFUSED="${RUNNING_REFUSED:+$RUNNING_REFUSED }$key"
        return "$APP_RUNNING_RC"
    fi
    quit_app "$key" "$app" && return 0
    RUNNING_REFUSED="${RUNNING_REFUSED:+$RUNNING_REFUSED }$key"
    return "$APP_RUNNING_RC"
}

install_cask() {
    local key="$1" pkg="$2" bundle="$3" dry_run="${4:-false}"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] brew install --cask %s\n" "$pkg"
        return 0
    fi
    if ! command -v brew &>/dev/null; then
        echo "  ❌  Homebrew not found. Install Homebrew first: https://brew.sh/" >&2
        return 1
    fi
    printf "  → Installing %s via Homebrew Cask (%s)...\n" "$key" "$pkg"
    # Adopt an existing /Applications bundle (-f over a manually installed app) instead of failing on "already an App at"
    HOMEBREW_CASK_OPTS="--adopt ${HOMEBREW_CASK_OPTS:-}" brew install --cask "$pkg"
    # brew can exit 0 without leaving the bundle behind, so confirm the app landed.
    if [[ -z "$(installed_app_path "$bundle")" ]]; then
        printf "  ❌  %s not found after brew install (%s); retry: rigz apps install -k %s\n" "$key" "$bundle" "$key" >&2
        return 1
    fi
    printf "  ✅  Installed %s (%s)\n" "$key" "$bundle"
}

# Installs the disk image that the catalog pins for this architecture. rigz downloads it and
# checks its sha256 (fetch_pinned); the image is mounted read-only and the app is copied out.
install_dmg() {
    local key="$1" bundle="$3" dry_run="${4:-false}" version
    version="$(app_field "$key" version)"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] fetch the pinned disk image of %s %s (sha256 checked) -> %s/%s\n" "$key" "$version" "$APPS_DIR" "$bundle"
        return 0
    fi

    local dmg_file mount_point
    printf "  → Downloading %s %s (pinned disk image)...\n" "$key" "$version"
    if ! dmg_file="$(fetch_pinned "$key")"; then
        printf "  ❌  The disk image of %s was not downloaded\n" "$key" >&2
        return 1
    fi

    printf "  → Mounting DMG and copying %s to %s...\n" "$bundle" "$APPS_DIR"
    mount_point="$(hdiutil attach -nobrowse -readonly "$dmg_file" | awk '/\/Volumes\// {sub(/^.*\/Volumes\//, "/Volumes/"); print; exit}')"
    if [[ -z "$mount_point" ]]; then
        echo "  ❌  Failed to mount $dmg_file" >&2
        return 1
    fi
    local src_app="$mount_point/$bundle" mounted_apps
    if [[ ! -d "$src_app" ]]; then
        src_app=""
        shopt -s nullglob
        mounted_apps=("$mount_point"/*.app)
        shopt -u nullglob
        [[ ${#mounted_apps[@]} -gt 0 ]] && src_app="${mounted_apps[0]}"
    fi

    if [[ -z "$src_app" ]]; then
        hdiutil detach "$mount_point" -quiet || true
        echo "  ❌  $bundle not found inside mounted DMG ($mount_point)" >&2
        return 1
    fi

    rm -rf "${APPS_DIR:?}/$bundle"
    cp -R "$src_app" "$APPS_DIR/$bundle"
    hdiutil detach "$mount_point" -quiet || true
    printf "  ✅  Installed %s (%s/%s)\n" "$key" "$APPS_DIR" "$bundle"
}

# Mac App Store installs need two things no script can check up front: an App Store sign-in
# (mas 7 has no `account` command) and a terminal, because mas 7 installs through sudo. So mas
# apps are deferred when there is no terminal (agents, scripts), and a human is asked once per run
# whether they are signed in. Deferred keys collect in MAS_DEFERRED; cmd_install reports them.
# RIGZ_MAS_READY=yes|no presets the answer (tests; or a signed-in human running non-interactively).
MAS_DEFERRED=""
MAS_READY="${RIGZ_MAS_READY:-}"

# True when this run may call mas. Asks at most once.
mas_ready() {
    if [[ -z "$MAS_READY" ]]; then
        if [[ ! -t 0 || ! -t 1 ]]; then
            MAS_READY="no"
        else
            local answer=""
            echo "  ℹ️   Mac App Store apps need an App Store sign-in (no command can check it). Opening the App Store..."
            open -a "App Store" 2>/dev/null || true
            read -r -p "  Press Enter once you are signed in, or s to skip Mac App Store apps: " answer || answer="s"
            if [[ "$answer" =~ ^[SsNn] ]]; then MAS_READY="no"; else MAS_READY="yes"; fi
        fi
    fi
    [[ "$MAS_READY" == "yes" ]]
}

# Returns 0 when installed, 3 when deferred (no terminal, or the user skipped), 1 on failure.
install_mas() {
    local key="$1" pkg="$2" bundle="$3" dry_run="${4:-false}"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] mas install %s (falls back to: mas get %s)\n" "$pkg" "$pkg"
        return 0
    fi
    if ! mas_ready; then
        MAS_DEFERRED="${MAS_DEFERRED:+$MAS_DEFERRED }$key"
        printf "  ⏭️   %-16s deferred (Mac App Store needs a terminal and an App Store sign-in)\n" "$key"
        return 3
    fi
    if ! command -v mas &>/dev/null && command -v brew &>/dev/null; then
        echo "  → Installing 'mas' (Mac App Store CLI) via Homebrew..."
        brew install mas || true
    fi
    if ! command -v mas &>/dev/null; then
        printf "  ❌  %s: mas not found — run: brew install mas\n" "$key" >&2
        return 1
    fi
    printf "  → Installing %s from Mac App Store (id: %s)...\n" "$key" "$pkg"
    # `install` only re-installs an app this Apple account already got; `get` obtains a free app
    # first (what brew bundle does too). Both can exit 0 without the app, so check the bundle.
    if { mas install "$pkg" || mas get "$pkg"; } && [[ -n "$(installed_app_path "$bundle")" ]]; then
        printf "  ✅  Installed %s (%s)\n" "$key" "$bundle"
        return 0
    fi
    printf "  ❌  Could not install %s via mas (signed in to the App Store? paid apps must be bought first).\n" "$key" >&2
    printf "      Opening its App Store page: macappstore://apps.apple.com/app/id%s\n" "$pkg" >&2
    open "macappstore://apps.apple.com/app/id${pkg}" 2>/dev/null || true
    return 1
}

install_single_app() {
    local key="$1" src="$2" pkg="$3" bundle="$4" force="${5:-false}" dry_run="${6:-false}"
    if [[ "$force" != "true" ]] && is_app_installed "$src" "$pkg" "$bundle"; then
        printf "  ✅  %-16s already installed (%s)\n" "$key" "$bundle"
        run_hook "$key" install "$APPS_DIR/$bundle" "$dry_run" || true
        configure_app_defaults "$key" "$dry_run"
        return 0
    fi
    local app_path
    app_path="$(installed_app_path "$bundle")"
    if [[ -n "$app_path" ]]; then
        ensure_not_running "$key" "$app_path" install "$dry_run" || return $?
    fi

    case "$src" in
        cask) install_cask "$key" "$pkg" "$bundle" "$dry_run" || return 1 ;;
        dmg) install_dmg "$key" "$pkg" "$bundle" "$dry_run" || return 1 ;;
        mas) install_mas "$key" "$pkg" "$bundle" "$dry_run" || return $? ;;
        *)
            printf "  ❌  %s: unknown source '%s'\n" "$key" "$src" >&2
            return 1
            ;;
    esac
    run_hook "$key" install "$APPS_DIR/$bundle" "$dry_run" || true
    configure_app_defaults "$key" "$dry_run"
}

uninstall_single_app() {
    local key="$1" src="$2" pkg="$3" bundle="$4" dry_run="${5:-false}" app_path
    app_path="$(installed_app_path "$bundle")"
    if [[ -z "$app_path" ]]; then
        printf "  ✅  %-16s not installed (%s)\n" "$key" "$bundle"
        return 0
    fi
    ensure_not_running "$key" "$app_path" uninstall "$dry_run" || return $?

    case "$src" in
        cask)
            if [[ "$dry_run" == "true" ]]; then
                printf "  [dry-run] brew uninstall --cask %s\n" "$pkg"
            else
                if ! command -v brew &>/dev/null; then
                    echo "  ❌  Homebrew not found. Install Homebrew first: https://brew.sh/" >&2
                    return 1
                fi
                printf "  → Uninstalling %s via Homebrew Cask (%s)...\n" "$key" "$pkg"
                brew uninstall --cask "$pkg" || {
                    printf "  ❌  brew could not uninstall %s (not installed through Homebrew? remove %s manually)\n" "$key" "$app_path" >&2
                    return 1
                }
            fi
            ;;
        dmg)
            if [[ "$dry_run" == "true" ]]; then
                printf "  [dry-run] rm -rf %q\n" "$app_path"
            else
                rm -rf "${app_path:?}"
                printf "  ✅  Removed %s\n" "$app_path"
            fi
            ;;
        mas)
            if [[ "$dry_run" == "true" ]]; then
                printf "  [dry-run] sudo mas uninstall %s\n" "$pkg"
            elif command -v mas &>/dev/null && { [[ -t 0 ]] || elevation_ready; }; then
                printf "  → Uninstalling %s via mas (as root)...\n" "$key"
                # The full path: sudo looks in its own PATH, which can be without Homebrew.
                run_elevated "$(command -v mas)" uninstall "$pkg" || return 1
            else
                printf "  ⚠️   Cannot uninstall %s without an interactive terminal; run: sudo mas uninstall %s\n" "$key" "$pkg"
                return 1
            fi
            ;;
        *)
            printf "  ❌  %s: unknown source '%s'\n" "$key" "$src" >&2
            return 1
            ;;
    esac
    run_hook "$key" uninstall "$app_path" "$dry_run" || true
    [[ "$dry_run" == "true" ]] || printf "  ✅  Uninstalled %s\n" "$key"
}
