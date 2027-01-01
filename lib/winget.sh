#!/usr/bin/env bash
# lib/winget.sh
# Windows host app upgrades through winget.exe from WSL2 for rigz update: a preview, running apps left
# out, elevation through gsudo.exe or sudo.exe, each package's result read from winget's output (it
# exits 0 when an installer fails), a retry without elevation, and packages remembered for it.
# Needs lib/common.sh and lib/report.sh. SOURCE this file. WSL2 only.

WINGET_UPGRADE_IDS=()
# 1: close running apps that have an upgrade pending (RIGZ_APPS_AUTOCLOSE=1) instead of leaving them out.
WINGET_AUTOCLOSE="${WINGET_AUTOCLOSE:-0}"
# Apps to close before the upgrade: "<key>\t<package>\t<image>".
WINGET_CLOSE=()
# 0: leave the closed apps closed (RIGZ_APPS_REOPEN=0).
WINGET_REOPEN="${WINGET_REOPEN:-1}"
# Apps that were closed, to reopen after the upgrade: "<key>\t<image>\t<exe path, or empty>".
WINGET_CLOSED=()
# Catalog programs without a window: a run that was stopped is not started again.
WINGET_NO_REOPEN=(op.exe exiftool.exe gsudo.exe)

WINGET_FLAGS=(--silent --disable-interactivity --accept-source-agreements --accept-package-agreements)
WINGET_LOG=""


# winget lists these as upgradable but leaves them to their own updater.
WINGET_SELF_UPDATING=(Microsoft.Edge Microsoft.EdgeWebView2Runtime)
# Packages that upgraded only without elevation (user scope, or an installer that refuses admin).
WINGET_UNELEVATED_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/rigz/winget-unelevated.txt"

# Prints "<id>\t<installed version>" for each package listed in `winget upgrade` output $1, read from
# the Id and Version columns between the header and the summary line. Prints nothing when the table
# cannot be read (e.g. a winget in another language), and the caller falls back to `upgrade --all`.
pending_upgrade_rows() {
    awk '
        !start && /(^| )Id( |$)/ && /Version/ { id = index($0, "Id"); ver = index($0, "Version"); av = index($0, "Available"); next }
        id && !start && /^-+$/ { start = 1; next }
        start && (/^[[:space:]]*$/ || / upgrades? available/ || /require explicit targeting/) { exit }
        start {
            v = substr($0, id, ver - id); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            c = av > ver ? substr($0, ver, av - ver) : ""; gsub(/^[[:space:]]+|[[:space:]]+$/, "", c)
            if (v != "") print v "\t" c
        }
    ' <<<"$1"
}

# Prints the package IDs listed in `winget upgrade` output $1, one per line (see pending_upgrade_rows).
pending_upgrade_ids() {
    pending_upgrade_rows "$1" | cut -f1
}

# Prints one line per package that winget output file $1 tried: "ok\t<id>\t<version>" or
# "fail\t<id>\t<reason>". A package tried twice (the user-scope retry) keeps its last result.
# winget exits 0 when an installer fails (and gsudo passes that on), so its words are the evidence.
winget_results() {
    tr -d '\r' <"$1" | awk -F'\t' '
        function flush() {
            if (id == "") return
            if (ok) res[id] = "ok\t" id "\t" ver
            else res[id] = "fail\t" id "\t" (reason != "" ? reason : "no \"Successfully installed\" message")
            if (!(id in seen)) { seen[id] = 1; order[++n] = id }
            id = ""; ok = 0; reason = ""; ver = ""
        }
        # Printed after each package of an elevated batch (winget_batch_command). It tells what happened
        # to a package that winget gave up on before "Found": 0x8A150056 is an installer that refuses
        # administrator rights, 0x8A15002B means no applicable upgrade (not a failure).
        /^rigz-winget-exit / {
            split($0, m, " ")
            if (m[3] == "-1978335146" && !ok) reason = "installer refuses administrator rights"
            if (tolower(id) == tolower(m[2])) { flush(); next }
            flush()
            if (m[3] == "0" || m[3] == "-1978335189") next
            id = m[2]
            reason = m[3] == "-1978335146" ? "installer refuses administrator rights" : "winget exit code " m[3]
            flush()
            next
        }
        match($0, /Found .* \[[^]]+\] Version [^ ]+/) {
            flush()
            s = substr($0, RSTART, RLENGTH)
            ver = s; sub(/^.* Version /, "", ver)
            sub(/^.*\[/, "", s); sub(/\].*$/, "", s); id = s
            next
        }
        id == "" { next }
        /Successfully installed/ { ok = 1; next }
        /not permitted from an administrator context/ { reason = "user-scope package, cannot be upgraded elevated"; next }
        /Installer failed with exit code/ && reason == "" { r = $0; sub(/^.*Installer failed/, "Installer failed", r); reason = r; next }
        /[0-9]+ package\(s\) have/ { flush(); next }
        END { flush(); for (i = 1; i <= n; i++) print res[order[i]] }
    '
}

# Succeeds when Windows image $1 is, or may be, the terminal this shell runs in: closing it would end
# the update. Windows Terminal always counts, since WT_SESSION is not set when Windows opens it as the
# default terminal.
may_host_this_shell() {
    case "$1" in
        WindowsTerminal.exe) return 0 ;;
        Code.exe) [[ "${TERM_PROGRAM:-}" == vscode ]] ;;
        *) return 1 ;;
    esac
}

# Plans the winget upgrade for preview $1. An installer may close a running app, fail on files in use,
# or ask for a restart, so running catalog apps are left out and the rest is upgraded by ID. With
# WINGET_AUTOCLOSE=1 they stay in the plan and go to WINGET_CLOSE for close_winget_apps, except one
# that may host this shell. Sets WINGET_UPGRADE_IDS (empty: upgrade --all) and prints the plan.
plan_winget_upgrades() {
    local preview="$1" ids key pkg image pids skipped="" hosts="" closing="" skipped_pkgs="" id
    WINGET_UPGRADE_IDS=()
    WINGET_CLOSE=()
    command -v jq &>/dev/null || return 0
    ids="$(pending_upgrade_ids "$preview")"
    while IFS=$'\t' read -r key pkg image; do
        if [[ -n "$ids" ]]; then
            grep -qixF -- "$pkg" <<<"$ids" || continue
        else
            grep -qiwF -- "$pkg" <<<"$preview" || continue
        fi
        pids="$(windows_pids_of "$image")"
        [[ -z "$pids" ]] && continue
        if [[ "$WINGET_AUTOCLOSE" -eq 1 ]]; then
            if ! may_host_this_shell "$image"; then
                closing+="${closing:+, }$key ($image)"
                WINGET_CLOSE+=("$key"$'\t'"$pkg"$'\t'"$image")
                continue
            fi
            hosts+="${hosts:+, }$key ($image)"
        else
            skipped+="${skipped:+, }$key ($image)"
        fi
        skipped_pkgs+="$pkg"$'\n'
    done < <(jq -r '.[] | select(.source == "winget") | [.key, .package, (.process // .bundle)] | @tsv' "${APPS_JSON_PATH:-$RIGZ_ROOT/modules/apps/data/apps.linux.json}")
    [[ -n "$closing" ]] && printf "  ⚠️  Will be closed before the upgrade (save your work first): %s\n" "$closing"
    [[ -z "$skipped$hosts$closing" ]] && return 0
    if [[ -z "$ids" ]]; then
        [[ -n "$skipped$hosts" ]] && printf "  ⚠️  Running, with an upgrade pending: %s. The upgrade list could not be read, so winget upgrades everything: close them first, or their installers may close them, fail, or ask for a restart.\n" "$skipped$hosts"
        return 0
    fi
    if [[ -n "$skipped" ]]; then
        hook_say "  ⚠️  Left out while running: $skipped. Close them, then run: {{run: rigz update apps}} (or let rigz close them: {{run: RIGZ_APPS_AUTOCLOSE=1 rigz update apps}})"
        note_action "winget left out running apps: $skipped (close them, then run: {{run: rigz update apps}}; or let rigz close them: {{run: RIGZ_APPS_AUTOCLOSE=1 rigz update apps}})"
    fi
    if [[ -n "$hosts" ]]; then
        printf "  ⚠️  Left out, since this shell may run inside it: %s\n" "$hosts"
        note_action "winget left out $hosts: this shell may run inside it (close it, then press Win+R and run: {{run: conhost.exe cmd /k winget upgrade --id <package id>}})"
    fi
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        grep -qixF -- "$id" <<<"$skipped_pkgs" || WINGET_UPGRADE_IDS+=("$id")
    done <<<"$ids"
    # Nothing left to upgrade: a marker the caller reads as "skip winget".
    [[ ${#WINGET_UPGRADE_IDS[@]} -eq 0 ]] && WINGET_UPGRADE_IDS=("-")
    return 0
}

# Prints the path of the .exe that runs as Windows image $1; empty when Windows hides it (an app that
# runs elevated).
windows_exe_path_of() {
    local name="${1%.exe}" q="'"
    run_pwsh "Get-Process -Name '${name//$q/$q$q}' -ErrorAction SilentlyContinue | Where-Object { \$_.Path } | Select-Object -First 1 -ExpandProperty Path" || true
}

# Prints what can start Windows image $1, best first: its former path $2 when that still exists, then
# a Start menu shortcut to that image (an upgrade can move the app to another folder).
windows_launch_targets() {
    local image="$1" path="$2" q="'"
    run_pwsh "
        \$path = '${path//$q/$q$q}'
        if (\$path -and (Test-Path -LiteralPath \$path)) { \$path }
        \$shell = New-Object -ComObject WScript.Shell
        \$menus = [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms')
        Get-ChildItem -Path \$menus -Recurse -Filter *.lnk -ErrorAction SilentlyContinue |
            Where-Object { (\$shell.CreateShortcut(\$_.FullName).TargetPath -split '\\\\')[-1] -eq '${image//$q/$q$q}' } |
            Select-Object -First 1 -ExpandProperty FullName
    " || true
}

# Succeeds when Windows image $1 runs within QUIT_WAIT_SECONDS.
wait_until_running() {
    local i
    for ((i = 0; i < QUIT_WAIT_SECONDS * 4; i++)); do
        [[ -n "$(windows_pids_of "$1")" ]] && return 0
        sleep 0.25
    done
    return 1
}

# Starts Windows app $1 (image $2, former path $3) and checks that it runs. explorer.exe starts it in
# the normal session, without administrator rights; it exits 1 even when that works.
reopen_windows_app() {
    local image="$2" path="$3" target explorer_bin
    explorer_bin="$(win_system32_bin "${EXPLORER_BIN:-explorer.exe}")" || explorer_bin=/mnt/c/Windows/explorer.exe
    while IFS= read -r target; do
        [[ -n "$target" ]] || continue
        "$explorer_bin" "$target" </dev/null >/dev/null 2>&1 || true
        wait_until_running "$image" && return 0
    done <<<"$(windows_launch_targets "$image" "$path")"
    return 1
}

# Reopens the apps in WINGET_CLOSED, whether their upgrade worked or not. Skips one that its installer
# started already. An app that does not come back goes to the summary.
reopen_winget_apps() {
    local entry key image path left=""
    for entry in ${WINGET_CLOSED[@]+"${WINGET_CLOSED[@]}"}; do
        IFS=$'\t' read -r key image path <<<"$entry"
        if [[ "$WINGET_REOPEN" -ne 1 ]]; then
            left+="${left:+, }$key"
        elif [[ -n "$(windows_pids_of "$image")" ]]; then
            printf "  ✅  %s runs again (its installer started it)\n" "$key"
        elif reopen_windows_app "$key" "$image" "$path"; then
            printf "  ✅  Reopened %s\n" "$key"
        else
            printf "  ⚠️  Could not reopen %s\n" "$key"
            note_action "could not reopen $key after the upgrade (start it from the Start menu)"
        fi
    done
    [[ -n "$left" ]] && note_action "closed for the upgrade: $left (start them again if their installers did not)"
    WINGET_CLOSED=()
    return 0
}

# Closes the apps in WINGET_CLOSE and records them in WINGET_CLOSED for reopen_winget_apps. One that
# does not close is taken out of the plan.
close_winget_apps() {
    local entry key pkg image id kept path
    WINGET_CLOSED=()
    for entry in ${WINGET_CLOSE[@]+"${WINGET_CLOSE[@]}"}; do
        IFS=$'\t' read -r key pkg image <<<"$entry"
        path=""
        [[ "$WINGET_REOPEN" -eq 1 ]] && path="$(windows_exe_path_of "$image")"
        if close_windows_app "$key" "$image"; then
            grep -qixF -- "$image" <<<"$(printf '%s\n' "${WINGET_NO_REOPEN[@]}")" \
                || WINGET_CLOSED+=("$key"$'\t'"$image"$'\t'"$path")
            continue
        fi
        printf "  ⚠️  Could not close %s; it is left out.\n" "$key"
        note_action "winget left out $key: $image could not be closed (close it, then run: {{run: rigz update apps}})"
        [[ ${#WINGET_UPGRADE_IDS[@]} -eq 0 ]] && continue
        kept=()
        for id in "${WINGET_UPGRADE_IDS[@]}"; do
            [[ "${id,,}" == "${pkg,,}" ]] || kept+=("$id")
        done
        WINGET_UPGRADE_IDS=(${kept[@]+"${kept[@]}"})
        [[ ${#WINGET_UPGRADE_IDS[@]} -eq 0 ]] && WINGET_UPGRADE_IDS=("-")
    done
    return 0
}

# Prints a PowerShell script, encoded for -EncodedCommand, that runs winget $1 for each ID "$2..." and
# prints "rigz-winget-exit <id> <exit code>" after each one (winget_results reads it).
winget_batch_command() {
    local winget_win="$1" id list="" flags="${WINGET_FLAGS[*]}" q="'"
    shift
    for id in "$@"; do list+="${list:+,}'${id//$q/$q$q}'"; done
    printf '%s\n' "\$ProgressPreference = 'SilentlyContinue'" \
        '[Console]::OutputEncoding = [Text.Encoding]::UTF8' \
        "foreach (\$id in @($list)) {" \
        "    & '${winget_win//$q/$q$q}' upgrade --exact --id \$id $flags" \
        "    Write-Output \"rigz-winget-exit \$id \$LASTEXITCODE\"" \
        '}' 'exit 0' | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n'
}

# Runs `winget upgrade` through runner "$@" (winget.exe, or gsudo.exe/sudo.exe plus winget.exe):
# `--all`, or the IDs that plan_winget_upgrades kept. Elevated, all IDs run in one call: each elevated
# call opens its own UAC prompt, and a prompt nobody answers fails that package after two minutes.
# Output goes to WINGET_LOG as well.
run_winget_upgrades() {
    local step_runner=() id
    if [[ $# -gt 1 ]]; then step_runner=(run_elevated_checked "$@"); else step_runner=(run_logged "$@"); fi
    if [[ ${#WINGET_UPGRADE_IDS[@]} -eq 0 ]]; then
        try_step "winget upgrade" "${step_runner[@]}" upgrade --all "${WINGET_FLAGS[@]}" </dev/null
        return 0
    fi
    [[ "${WINGET_UPGRADE_IDS[0]}" == "-" ]] && { echo "  ℹ️  No other winget upgrades pending."; return 0; }
    if [[ $# -gt 1 ]]; then
        try_step "winget upgrade ${WINGET_UPGRADE_IDS[*]}" run_elevated_checked "$1" powershell.exe -NoProfile -NonInteractive \
            -InputFormat None -OutputFormat Text -EncodedCommand "$(winget_batch_command "$2" "${WINGET_UPGRADE_IDS[@]}")" </dev/null
        return 0
    fi
    for id in "${WINGET_UPGRADE_IDS[@]}"; do
        try_step "winget upgrade $id" "${step_runner[@]}" upgrade --exact --id "$id" "${WINGET_FLAGS[@]}" </dev/null
    done
}

# Run a command, show its output live (through winget_display), and append the output to WINGET_LOG.
run_logged() {
    local rc=0
    { "$@" 2>&1 | tee -a "${WINGET_LOG:-/dev/null}" | winget_display; } && rc=0 || rc=$?
    return "$rc"
}

# Filters winget output for the terminal: drops the license boilerplate printed for every package and
# the table of pending upgrades (the preview already showed it), and indents the rest under the section.
# WINGET_LOG keeps the full output.
winget_display() {
    awk '
        /This application is licensed to you by its owner\./ { next }
        /^rigz-winget-exit / { next }
        /Microsoft is not responsible for, nor does it grant any licenses to, third-party packages\./ { next }
        /(^| )Id( |$)/ && /Version/ && /Available/ { table = 1; next }
        table && (/ upgrades? available\./ || /^[[:space:]]*$/) { table = 0; next }
        table { next }
        { print "    " $0; fflush() }
    '
}

# Reads what winget did from WINGET_LOG, retries user-scope packages without elevation (an elevated
# winget refuses them), and records upgrades and failures for the summary. $1 is the winget binary,
# $2 is 1 when the upgrade ran elevated, $3 is the preview table.
report_winget_results() {
    local winget_bin="$1" elevated="$2" preview="$3" results status id detail retry=() rows old tried
    results="$(winget_results "$WINGET_LOG")"
    # Elevated, a user-scope package is refused, and some installers (Spotify) fail as administrator:
    # retry every failure once without elevation, and remember the ones that worked for the next run.
    if [[ "$elevated" -eq 1 ]]; then
        while IFS=$'\t' read -r status id detail; do
            [[ "$status" == fail ]] && retry+=("$id")
        done <<<"$results"
        for id in ${retry[@]+"${retry[@]}"}; do
            echo "  → Retrying $id without elevation..."
            run_logged "$winget_bin" upgrade --exact --id "$id" "${WINGET_FLAGS[@]}" </dev/null || true
        done
        if [[ ${#retry[@]} -gt 0 ]]; then
            results="$(winget_results "$WINGET_LOG")"
            for id in "${retry[@]}"; do
                grep -qixF -- "ok"$'\t'"$id" <<<"$(cut -f1,2 <<<"$results")" && remember_unelevated "$id"
            done
        fi
    fi
    rows="$(pending_upgrade_rows "$preview")"
    tried=""
    while IFS=$'\t' read -r status id detail; do
        [[ -n "$id" ]] || continue
        tried+="$id"$'\n'
        if [[ "$status" == ok ]]; then
            old="$(awk -F'\t' -v i="$id" 'tolower($1) == tolower(i) { print $2; exit }' <<<"$rows")"
            note_upgraded "$(printf '%-24s %s -> %s' "$id" "${old:-?}" "$detail")"
        else
            printf "  ⚠️  winget %s failed: %s\n" "$id" "$detail"
            note_failure "winget $id: $detail" "rigz update apps"
        fi
    done <<<"$results"
    # A per-package failure says more than the exit code of the whole call.
    if grep -q '^fail' <<<"$results"; then
        report_drop_failures "winget upgrade"
    fi
        # Packages winget listed but never tried: one that updates itself, a pin, or a newer version
    # that needs a reinstall. Only a pin or a reinstall needs the user.
    if [[ -n "$tried" ]] || grep -q "^rigz-winget-exit " "$WINGET_LOG"; then
        local pins="" pins_read=0
        while IFS= read -r id; do
            [[ -n "$id" ]] || continue
            grep -qixF -- "$id" <<<"$tried" && continue
            [[ ${#WINGET_UPGRADE_IDS[@]} -gt 0 && "${WINGET_UPGRADE_IDS[0]}" != "-" ]] \
                && ! grep -qixF -- "$id" <<<"$(printf '%s\n' "${WINGET_UPGRADE_IDS[@]}")" && continue
            if grep -qixF -- "$id" <<<"$(printf '%s\n' "${WINGET_SELF_UPDATING[@]}")"; then
                echo "  ℹ️  $id updates itself; winget leaves it to its own updater."
                continue
            fi
            if [[ "$pins_read" -eq 0 ]]; then
                pins="$("$winget_bin" pin list </dev/null 2>/dev/null | tr -d '\r' || true)"
                pins_read=1
            fi
            if grep -qiwF -- "$id" <<<"$pins"; then
                note_action "winget: $id is pinned, so it was not upgraded (to upgrade it: {{run: winget.exe pin remove --id $id}})"
            elif grep -q "different install technology" "$WINGET_LOG"; then
                note_action "winget did not try $id: its newer version probably uses a different install technology (check: {{run: winget.exe upgrade --id $id}}; then uninstall it and install it again)"
            else
                note_action "winget did not try $id (check: {{run: winget.exe upgrade --id $id}})"
            fi
        done <<<"$(cut -f1 <<<"$rows")"
    fi
}

# Adds package $1 to WINGET_UNELEVATED_FILE.
remember_unelevated() {
    mkdir -p "$(dirname "$WINGET_UNELEVATED_FILE")"
    grep -qixF -- "$1" "$WINGET_UNELEVATED_FILE" 2>/dev/null || printf '%s\n' "$1" >>"$WINGET_UNELEVATED_FILE"
}

# Before the elevated upgrade, upgrades the pending packages in WINGET_UNELEVATED_FILE without
# elevation, so they skip the elevated attempt that fails, and takes them out of the elevated plan.
# winget binary $1, preview table $2.
run_remembered_unelevated() {
    local winget_bin="$1" preview="$2" id ids planned=0 done_ids="" kept=()
    [[ -s "$WINGET_UNELEVATED_FILE" ]] || return 0
    [[ "${WINGET_UPGRADE_IDS[0]:-}" == "-" ]] && return 0
    [[ ${#WINGET_UPGRADE_IDS[@]} -gt 0 ]] && planned=1
    ids="$(pending_upgrade_ids "$preview")"
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        grep -qixF -- "$id" "$WINGET_UNELEVATED_FILE" || continue
        if [[ "$planned" -eq 1 ]] && ! grep -qixF -- "$id" <<<"$(printf '%s\n' "${WINGET_UPGRADE_IDS[@]}")"; then
            continue
        fi
        echo "  → Upgrading $id without elevation (it failed elevated before)..."
        try_step "winget upgrade $id" run_logged "$winget_bin" upgrade --exact --id "$id" "${WINGET_FLAGS[@]}" </dev/null
        done_ids+="$id"$'\n'
    done <<<"$ids"
    if [[ "$planned" -eq 1 && -n "$done_ids" ]]; then
        for id in "${WINGET_UPGRADE_IDS[@]}"; do
            grep -qixF -- "$id" <<<"$done_ids" || kept+=("$id")
        done
        WINGET_UPGRADE_IDS=(${kept[@]+"${kept[@]}"})
        [[ ${#WINGET_UPGRADE_IDS[@]} -eq 0 ]] && WINGET_UPGRADE_IDS=("-")
    fi
    return 0
}

# Preview pending Windows host updates via `winget.exe upgrade`, leave out catalog apps that are running
# (or close them after the prompt and reopen them at the end, with WINGET_AUTOCLOSE=1), and ask (in a terminal) before upgrading the rest. When interactive and gsudo.exe / sudo.exe is
# available, elevates so installers run unattended with --silent. Without a TTY the prompt is skipped.
winget_upgrade_with_preview() {
    local winget_bin="${1:-winget.exe}" preview=""
    preview="$("$winget_bin" upgrade --accept-source-agreements </dev/null 2>/dev/null | tr -d '\r' || true)"
    if [[ -n "$preview" ]] && grep -qi "No installed package found\|No applicable upgrade found" <<<"$preview"; then
        echo "  ✅  No Windows host (winget.exe) updates pending."
        return 0
    fi
    if [[ -t 0 && -t 1 && -n "$preview" ]]; then
        printf '%s\n' "$preview" | sed 's/^/    /'
    fi
    plan_winget_upgrades "$preview"
    if [[ -t 0 && -t 1 ]]; then
        if [[ -n "$preview" ]]; then
            local answer=""
            read -r -p "  Update Windows host apps via winget.exe now? [Y/n] " answer || true
            if [[ "$answer" =~ ^[Nn] ]]; then
                hook_say "  Skipping Windows host updates (run later: {{run: rigz update apps}})."
                return 0
            fi
        fi
        close_winget_apps
        local gsudo_bin="" elevated_winget=""
        # gsudo.exe / sudo.exe need a Windows path: a /mnt/c/... argument fails with "Access is denied."
        elevated_winget="$(win_exe_arg "$winget_bin")"
        if gsudo_bin="$(find_gsudo_bin)"; then
            run_remembered_unelevated "$winget_bin" "$preview"
            echo "  🔑 Elevating with gsudo.exe for silent winget upgrade..."
            run_winget_upgrades "$gsudo_bin" "$elevated_winget"
            report_winget_results "$winget_bin" 1 "$preview"
            reopen_winget_apps
            return 0
        elif command -v sudo.exe &>/dev/null; then
            run_remembered_unelevated "$winget_bin" "$preview"
            echo "  🔑 Elevating with sudo.exe for silent winget upgrade..."
            run_winget_upgrades sudo.exe "$elevated_winget"
            report_winget_results "$winget_bin" 1 "$preview"
            reopen_winget_apps
            return 0
        fi
    else
        close_winget_apps
    fi
    run_winget_upgrades "$winget_bin"
    report_winget_results "$winget_bin" 0 "$preview"
    reopen_winget_apps
}

# Run an elevated command (gsudo.exe / sudo.exe), show its output live, and fail when it was denied.
# gsudo.exe prints "Access is denied." and still exits 0 (bad path, refused UAC prompt), so the exit code alone hides it.
run_elevated_checked() {
    local log="" rc=0
    log="$(mktemp)"
    # pipefail (set at the top) makes the pipeline return the command's exit code.
    { "$@" 2>&1 | tee "$log" | winget_display; } && rc=0 || rc=$?
    if [[ "$rc" -eq 0 ]] && grep -qi "Access is denied" "$log"; then
        echo "  ❌  Elevated command reported \"Access is denied.\" but exited 0; treating it as a failure." >&2
        rc=1
    fi
    [[ -n "${WINGET_LOG:-}" ]] && cat "$log" >>"$WINGET_LOG"
    rm -f "$log"
    return "$rc"
}
