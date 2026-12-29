# shellcheck shell=bash
# modules/apps/lib/sources.linux.sh — install/uninstall per catalog source (winget | deb). Sourced by modules/apps/lib/backend.sh.
# Needs: APPS_DIR, common.sh, data.sh, hooks.sh.

winget_runner() {
    local winget_bin="$1"
    if [[ -n "${GSUDO_BIN:-}" || -z "${APPLICATIONS_DIR:-}${WINDOWS_APPS_DIR:-}" ]]; then
        local gsudo_bin=""
        if gsudo_bin="$(find_gsudo_bin)"; then
            printf '%s\n%s\n' "$gsudo_bin" "$(win_exe_arg "$winget_bin")"
            return 0
        fi
    fi
    printf '%s\n' "$winget_bin"
}

clean_orphaned_shortcuts() {
    local bundle="$1"
    [[ -n "${APPLICATIONS_DIR:-}${WINDOWS_APPS_DIR:-}" ]] && return 0
    [[ "$bundle" == *.exe ]] || return 0
    run_pwsh "
\$sh = New-Object -ComObject WScript.Shell
\$dirs = @(
  [Environment]::GetFolderPath('Desktop'),
  [Environment]::GetFolderPath('CommonDesktopDirectory'),
  [Environment]::GetFolderPath('Programs'),
  [Environment]::GetFolderPath('CommonPrograms')
) | Where-Object { \$_ -and (Test-Path \$_) }
foreach (\$d in \$dirs) {
  Get-ChildItem -Path \$d -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
    try {
      \$l = \$sh.CreateShortcut(\$_.FullName)
      if (\$l.TargetPath -and (Split-Path \$l.TargetPath -Leaf) -ieq '$bundle' -and -not (Test-Path \$l.TargetPath)) {
        Remove-Item -LiteralPath \$_.FullName -Force -ErrorAction SilentlyContinue
        Write-Output \$_.FullName
      }
    } catch {}
  }
}
" | while IFS= read -r removed_lnk; do
        [[ -n "$removed_lnk" ]] && printf "  🧹 Removed orphaned shortcut: %s\n" "$removed_lnk"
    done || true
}

install_winget() {
    local key="$1" pkg="$2" bundle="$3" dry_run="${4:-false}"
    ensure_not_running "$key" winget "$bundle" install "$dry_run" || return $?
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] winget.exe install --exact --id %s --accept-package-agreements --accept-source-agreements\n" "$pkg"
        return 0
    fi
    local winget_bin=""
    if ! winget_bin="$(find_winget_bin)"; then
        echo "  ❌  winget.exe not found (ensure WSL Windows interop is enabled and App Installer is installed on Windows)" >&2
        return 1
    fi
    local -a cmd=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && cmd+=("$line")
    done < <(winget_runner "$winget_bin")
    printf "  → Installing %s via winget (%s)...\n" "$key" "$pkg"
    if ! "${cmd[@]}" install --exact --id "$pkg" --accept-package-agreements --accept-source-agreements --silent --disable-interactivity </dev/null \
        && ! "${cmd[@]}" install --id "$pkg" --accept-package-agreements --accept-source-agreements --silent --disable-interactivity </dev/null; then
        printf "  ❌  Failed to install %s via winget\n" "$key" >&2
        return 1
    fi
    # gsudo can exit 0 on "Access is denied." (seen with per-user installers such as PowerToys),
    # so confirm the app landed and retry once unelevated before giving up.
    if [[ -z "$(installed_app_path "$bundle")" && "${#cmd[@]}" -gt 1 ]]; then
        printf "  → Retrying %s via winget without elevation...\n" "$key"
        "$winget_bin" install --exact --id "$pkg" --accept-package-agreements --accept-source-agreements --silent --disable-interactivity </dev/null || true
    fi
    if [[ -z "$(installed_app_path "$bundle")" ]]; then
        printf "  ❌  %s not found after winget install (elevation denied? approve the UAC prompt and run: rigz apps install -k %s)\n" "$key" "$key" >&2
        return 1
    fi
    printf "  ✅  Installed %s (%s)\n" "$key" "$bundle"
}

# Exit status of an install or uninstall that was refused because the app is running: 4, the
# code of rigz for "the state does not allow it". rigz apps exits with it when that was the only
# kind of failure, so a caller can tell "close the app" apart.
APP_RUNNING_RC=4
# true when -Q asked to quit a running app instead of refusing.
QUIT_RUNNING="${QUIT_RUNNING:-false}"
# Seconds to wait for an app to exit after a graceful close, and again after a forced one.

# Prints the PIDs (space-separated) of processes whose program lies inside directory $1, also
# when the program file was already deleted by an earlier reinstall. Empty when none run.
pids_running_from() {
    local dir exe target pid out=""
    # /proc/<pid>/exe holds the resolved path: resolve the directory too (~/Applications may be a link).
    dir="$(realpath -m -- "$1")"
    for exe in /proc/[0-9]*/exe; do
        target="$(readlink "$exe" 2>/dev/null)" || continue
        target="${target% (deleted)}"
        [[ "$target" == "$dir"/* ]] || continue
        pid="${exe#/proc/}"
        out+="${pid%/exe} "
    done
    printf '%s' "${out% }"
}

# Prints the directories a deb app $1 (bundle $2) runs from: its user-space directory, and the
# directory its /usr/bin program points into after an apt install.
deb_app_dirs() {
    local key="$1" bundle="$2" sys_dir
    printf '%s\n' "$USER_APPS_DIR/$key"
    if [[ -L "/usr/bin/$bundle" ]]; then
        sys_dir="$(dirname -- "$(readlink -f "/usr/bin/$bundle")")"
        [[ "$sys_dir" != "/usr/bin" ]] && printf '%s\n' "$sys_dir"
    fi
}

# Prints the PIDs of a running deb app $1 (bundle $2).
deb_app_pids() {
    local dir pids out=""
    while IFS= read -r dir; do
        pids="$(pids_running_from "$dir")"
        [[ -n "$pids" ]] && out+="$pids "
    done < <(deb_app_dirs "$1" "$2")
    printf '%s' "${out% }"
}

# Prints the Windows image name of winget app $1: its catalog "process" field, else its bundle $2
# (wt.exe only launches WindowsTerminal.exe).
windows_image_of() {
    local process
    process="$(app_field "$1" process)"
    printf '%s' "${process:-$2}"
}

# Quits a running app: a graceful close first, then a forced one (close_windows_app for winget apps).
quit_app() {
    local key="$1" src="$2" bundle="$3" pids
    if [[ "$src" == "winget" ]]; then
        close_windows_app "$key" "$(windows_image_of "$key" "$bundle")" && return 0
    else
        pids="$(deb_app_pids "$key" "$bundle")"
        printf "  → Closing %s (pid %s)...\n" "$key" "$pids"
        # shellcheck disable=SC2086 # one argument per PID
        kill -TERM $pids 2>/dev/null || true
        wait_until_gone deb_app_pids "$key" "$bundle" && return 0
        printf "  → %s did not close; forcing it to quit...\n" "$key"
        pids="$(deb_app_pids "$key" "$bundle")"
        # shellcheck disable=SC2086 # one argument per PID
        [[ -n "$pids" ]] && kill -KILL $pids 2>/dev/null || true
        wait_until_gone deb_app_pids "$key" "$bundle" && return 0
    fi
    printf "  ❌  Could not quit %s; close it yourself, then run the command again\n" "$key" >&2
    return 1
}

# Stops an install -f or uninstall ($4) of app $1 (source $2, bundle $3) while the app runs.
# Replacing a running app's files leaves a deb app on deleted files that may load files of the new
# version (and a GitKraken of another version starts beside it: its instance lock is named per
# version); a Windows installer may close the app, fail on files in use, or ask for a restart.
# With -Q (or a yes at the prompt in a terminal) the app is quit first; otherwise the call
# returns APP_RUNNING_RC. A dry run ($5) only reports.
ensure_not_running() {
    local key="$1" src="$2" bundle="$3" action="$4" dry_run="${5:-false}" pids where retry="" answer=""
    if [[ "$src" == "winget" ]]; then
        local image
        image="$(windows_image_of "$key" "$bundle")"
        pids="$(windows_pids_of "$image")"
        where="Windows PID $pids"
        if [[ -n "$pids" && "$image" == "WindowsTerminal.exe" && -n "${WT_SESSION:-}" ]]; then
            if [[ "$dry_run" == "true" ]]; then
                printf "  [dry-run] %s is running (%s) and hosts this shell: the real run must start from PowerShell or cmd.exe\n" "$key" "$where"
                return 0
            fi
            printf "  ❌  %s is running (%s), and this shell runs inside it: run 'rigz apps %s -k %s' from PowerShell or cmd.exe instead\n" \
                "$key" "$where" "$action" "$key" >&2
            return "$APP_RUNNING_RC"
        fi
    else
        pids="$(deb_app_pids "$key" "$bundle")"
        where="PID $pids"
    fi
    [[ -z "$pids" ]] && return 0
    [[ "$action" == install ]] && retry=" -f"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] %s is running (%s): the real run refuses unless -Q quits it first\n" "$key" "$where"
        return 0
    fi
    if [[ "$QUIT_RUNNING" != "true" && -t 0 && -t 1 ]]; then
        read -r -p "  $key is running ($where). Quit it now? [y/N] " answer || true
        [[ "$answer" =~ ^[Yy] ]] && QUIT_RUNNING="true"
    fi
    if [[ "$QUIT_RUNNING" != "true" ]]; then
        printf "  ❌  %s is running (%s): quit it, or let rigz quit it: rigz apps %s -k %s%s -Q\n" \
            "$key" "$where" "$action" "$key" "$retry" >&2
        return "$APP_RUNNING_RC"
    fi
    quit_app "$key" "$src" "$bundle" || return "$APP_RUNNING_RC"
}

install_deb() {
    local key="$1" bundle="$3" dry_run="${4:-false}"
    local app_dir="$USER_APPS_DIR/$key"
    ensure_not_running "$key" deb "$bundle" install "$dry_run" || return $?
    local version
    version="$(app_field "$key" version)"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] fetch the pinned .deb of %s %s (sha256 checked) && dpkg-deb -x <file> %s\n" "$key" "$version" "$app_dir"
        return 0
    fi

    # The package is pinned in the catalog: rigz downloads it and checks its sha256 before
    # anything is installed (fetch_pinned).
    local tmp_dir tmp_deb
    printf "  → Downloading %s %s (pinned .deb)...\n" "$key" "$version"
    if ! tmp_deb="$(fetch_pinned "$key")"; then
        printf "  ❌  The .deb of %s was not downloaded\n" "$key" >&2
        return 1
    fi
    tmp_dir="$(mktemp -d)"

    if elevation_ready && command -v apt-get &>/dev/null; then
        printf "  → Installing %s via apt-get...\n" "$key"
        if run_elevated apt-get install -y "$tmp_deb" >/dev/null 2>&1; then
            rm -rf "$tmp_dir"
            printf "  ✅  Installed %s (/usr/bin/%s)\n" "$key" "$bundle"
            return 0
        fi
    fi

    printf "  → Extracting %s into %s (WSL user-space WSLg install)...\n" "$key" "$app_dir"
    rm -rf "$app_dir"
    mkdir -p "$app_dir/bin" "$HOME/.local/bin"
    if ! dpkg-deb -x "$tmp_deb" "$app_dir"; then
        rm -rf "$tmp_dir"
        printf "  ❌  Failed to extract %s (.deb)\n" "$key" >&2
        return 1
    fi

    local elf_bin="$app_dir/usr/share/$key/$bundle"
    if [[ -x "$elf_bin" ]] && command -v ldd &>/dev/null && command -v apt-get &>/dev/null; then
        if ldd "$elf_bin" 2>/dev/null | grep -q "not found"; then
            printf "  → Resolving WSLg runtime libraries (libnspr4, libnss3, libasound2t64)...\n"
            (
                cd "$tmp_dir" || exit 1
                apt-get download libnspr4 libnss3 libasound2t64 >/dev/null 2>&1 || apt-get download libnspr4 libnss3 libasound2 >/dev/null 2>&1 || true
                for f in *.deb; do
                    [[ -f "$f" ]] || continue
                    dpkg-deb -x "$f" "$app_dir" 2>/dev/null || true
                done
            )
        fi
    fi
    rm -rf "$tmp_dir"

    # The scale arguments are Electron flags (GitKraken). A plain program reached through
    # usr/bin (SourceGit) gets only the caller's arguments: it would read a flag as a path.
    cat > "$app_dir/bin/$bundle" <<EOF
#!/usr/bin/env bash
export LD_LIBRARY_PATH="$app_dir/usr/lib/x86_64-linux-gnu\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
scale="\${GK_SCALE:-}"
if [[ -z "\$scale" ]] && command -v reg.exe &>/dev/null; then
    dpi_hex="\$(reg.exe query 'HKCU\\Control Panel\\Desktop\\WindowMetrics' /v AppliedDPI 2>/dev/null | tr -d '\r' | awk '/AppliedDPI/ {print \$NF}' || true)"
    if [[ "\$dpi_hex" =~ ^0x[0-9a-fA-F]+$ ]]; then
        dpi_dec=\$((dpi_hex))
        scale="\$(awk -v d="\$dpi_dec" 'BEGIN { s = d / 96.0; if (s > 1.0) printf "%.2g", s }')"
    fi
fi
scale_args=()
if [[ -n "\$scale" ]]; then
    export GDK_DPI_SCALE="\$scale"
    scale_args+=("--force-device-scale-factor=\$scale")
fi
if [[ -x "$app_dir/usr/share/$key/resources/bin/gitkraken.sh" ]]; then
    exec "$app_dir/usr/share/$key/resources/bin/gitkraken.sh" --no-sandbox "\${scale_args[@]}" "\$@"
elif [[ -x "$app_dir/usr/share/$key/$bundle" ]]; then
    exec "$app_dir/usr/share/$key/$bundle" --no-sandbox "\${scale_args[@]}" "\$@"
elif [[ -x "$app_dir/usr/bin/$bundle" ]]; then
    exec "$app_dir/usr/bin/$bundle" "\$@"
fi
exit 1
EOF
    chmod +x "$app_dir/bin/$bundle"
    ln -sf "$app_dir/bin/$bundle" "$HOME/.local/bin/$bundle"
    printf "  ✅  Installed %s (%s/bin/%s)\n" "$key" "$app_dir" "$bundle"
}

install_single_app() {
    local key="$1" src="$2" pkg="$3" bundle="$4" force="${5:-false}" dry_run="${6:-false}"
    if [[ "$force" != "true" ]] && is_app_installed "$src" "$pkg" "$bundle"; then
        printf "  ✅  %-17s already installed (%s)\n" "$key" "$bundle"
        run_hook "$key" install "$(installed_app_path "$bundle")" "$dry_run" || return 1
        return 0
    fi

    case "$src" in
        winget) install_winget "$key" "$pkg" "$bundle" "$dry_run" || return $? ;;
        deb)    install_deb "$key" "$pkg" "$bundle" "$dry_run" || return $? ;;
        *)
            printf "  ❌  %s: unknown source '%s'\n" "$key" "$src" >&2
            return 1
            ;;
    esac
    run_hook "$key" install "$(installed_app_path "$bundle")" "$dry_run" || return 1
}

uninstall_single_app() {
    local key="$1" src="$2" pkg="$3" bundle="$4" dry_run="${5:-false}" app_path
    app_path="$(installed_app_path "$bundle")"
    if [[ -z "$app_path" ]]; then
        printf "  ✅  %-17s not installed (%s)\n" "$key" "$bundle"
        return 0
    fi

    case "$src" in
        winget)
            ensure_not_running "$key" winget "$bundle" uninstall "$dry_run" || return $?
            if [[ "$dry_run" == "true" ]]; then
                printf "  [dry-run] winget.exe uninstall --exact --id %s\n" "$pkg"
            else
                local winget_bin=""
                if ! winget_bin="$(find_winget_bin)"; then
                    echo "  ❌  winget.exe not found on PATH." >&2
                    return 1
                fi
                local -a cmd=()
                while IFS= read -r line; do
                    [[ -n "$line" ]] && cmd+=("$line")
                done < <(winget_runner "$winget_bin")
                printf "  → Uninstalling %s via winget (%s)...\n" "$key" "$pkg"
                "${cmd[@]}" uninstall --exact --id "$pkg" --accept-source-agreements --silent --disable-interactivity </dev/null || {
                    printf "  ❌  winget could not uninstall %s (remove %s manually on Windows)\n" "$key" "$app_path" >&2
                    return 1
                }
                clean_orphaned_shortcuts "$bundle"
            fi
            ;;
        deb)
            ensure_not_running "$key" deb "$bundle" uninstall "$dry_run" || return $?
            if [[ "$dry_run" == "true" ]]; then
                printf "  [dry-run] rm -rf %s/%s ~/.local/bin/%s\n" "$USER_APPS_DIR" "$key" "$bundle"
            else
                printf "  → Uninstalling %s (%s)...\n" "$key" "$app_path"
                rm -rf "${USER_APPS_DIR:?}/$key" "${APPS_DIR:?}/$bundle" "$HOME/.local/bin/$bundle"
                if [[ -x "/usr/bin/$bundle" ]] && elevation_ready; then
                    # The apt package name can differ from the catalog key (MDHero ships as md-hero).
                    local deb_pkg
                    deb_pkg="$(dpkg -S "/usr/bin/$bundle" 2>/dev/null | head -n 1 | cut -d: -f1)"
                    run_elevated apt-get remove -y "${deb_pkg:-$key}" >/dev/null 2>&1 || true
                fi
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
