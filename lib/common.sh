# shellcheck shell=bash
# lib/common.sh
# Shared helpers for every script: hashing, file permissions, PATH, the Windows host behind WSL2,
# running apps on macOS, and the sandbox names. The part of one system says so in its comment.

# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

sha256_stdin() {
    if command -v sha256sum &>/dev/null; then
        sha256sum | awk '{print $1}'
    elif command -v shasum &>/dev/null; then
        shasum -a 256 | awk '{print $1}'
    else
        openssl dgst -sha256 | awk '{print $NF}'
    fi
}

file_perm_octal() {
    local file="$1"
    if stat -c "%a" "$file" &>/dev/null; then
        stat -c "%a" "$file"
    else
        stat -f "%Lp" "$file"
    fi
}

# Portable in-place sed replacement that works on both GNU sed (Ubuntu/Linux) and BSD sed (macOS).
sed_in_place() {
    local expr="$1" file="$2"
    sed -i.rigz-bak "$expr" "$file" && rm -f "${file}.rigz-bak"
}

# Ensure Linuxbrew / Homebrew, nvm Node.js, and ~/go/bin are on PATH in non-interactive shells.
ensure_brew_in_path() {
    if ! command -v brew &>/dev/null; then
        local candidate
        local -a places=(
            "/home/linuxbrew/.linuxbrew/bin"
            "$HOME/.linuxbrew/bin"
            "/opt/homebrew/bin"
            "/usr/local/bin"
        )
        # RIGZ_BREW_PLACES, when set, replaces the places (folders, separated by ":"); empty
        # means none. The tests set it, so that a test without a brew stub cannot reach the
        # Homebrew of the machine and install something for real.
        if [[ -n "${RIGZ_BREW_PLACES+set}" ]]; then
            IFS=: read -r -a places <<<"$RIGZ_BREW_PLACES"
        fi
        for candidate in ${places[@]+"${places[@]}"}; do
            if [[ -x "$candidate/brew" ]]; then
                export PATH="$candidate:$candidate/../sbin:$PATH"
                break
            fi
        done
    fi
    if [[ -d "$HOME/go/bin" ]] || grep -qF 'go/bin' "$HOME/.zshrc" 2>/dev/null; then
        if [[ ":$PATH:" != *":$HOME/go/bin:"* ]]; then
            export PATH="$HOME/go/bin:$PATH"
        fi
    fi
    local nvm_root="${NVM_DIR:-$HOME/.nvm}/versions/node"
    if [[ -d "$nvm_root" ]]; then
        local latest_node_bin=""
        for d in "$nvm_root"/v*/bin; do
            [[ -d "$d" ]] && latest_node_bin="$d"
        done
        if [[ -n "$latest_node_bin" && ":$PATH:" != *":$latest_node_bin:"* ]]; then
            export PATH="$latest_node_bin:$PATH"
        fi
    fi
    if ! command -v docker &>/dev/null && [[ -x "/mnt/c/Program Files/Docker/Docker/resources/bin/docker" ]]; then
        export PATH="$PATH:/mnt/c/Program Files/Docker/Docker/resources/bin"
    fi
    return 0
}
# Detect if running inside WSL (Windows Subsystem for Linux). The old name of platform_is_wsl.
is_wsl() {
    platform_is_wsl
}

# Resolve the Windows host user profile directory (/mnt/c/Users/<user>) under WSL2.
resolve_win_home() {
    if [[ -n "${WIN_USER_HOME:-}" && -d "${WIN_USER_HOME}" ]]; then
        printf '%s\n' "$WIN_USER_HOME"
        return 0
    fi
    local from_path
    from_path="$(printf '%s' "${PATH:-}" | grep -oE '/mnt/[a-z]/Users/[^/:]+' | grep -vE '/(Public|Default|All Users)$' | head -n 1 || true)"
    if [[ -n "$from_path" && -d "$from_path" ]]; then
        printf '%s\n' "$from_path"
        return 0
    fi
    local d
    for d in /mnt/c/Users/*; do
        [[ -d "$d" ]] || continue
        case "$(basename "$d")" in
            "All Users"|"Default"|"Default User"|"Public"|"desktop.ini") continue ;;
        esac
        if [[ -d "$d/AppData" ]]; then
            printf '%s\n' "$d"
            return 0
        fi
    done
    return 1
}

# Open a URL in the Windows host browser (WSL2) or Linux/macOS desktop browser.
open_url() {
    local url="$1"
    if command -v wslview &>/dev/null; then
        wslview "$url" 2>/dev/null && return 0
    fi
    if command -v powershell.exe &>/dev/null; then
        powershell.exe -NoProfile -NonInteractive -Command "Start-Process '$url'" >/dev/null 2>&1 && return 0
    fi
    if command -v cmd.exe &>/dev/null; then
        cmd.exe /c start "" "$url" >/dev/null 2>&1 && return 0
    fi
    if command -v xdg-open &>/dev/null; then
        xdg-open "$url" >/dev/null 2>&1 && return 0
    fi
    if command -v open &>/dev/null; then
        open "$url" >/dev/null 2>&1 && return 0
    fi
    echo "Error: Could not find a browser launcher (wslview, powershell.exe, xdg-open)." >&2
    return 1
}

# Prints how to call Windows program $1 (e.g. taskkill.exe): as named when it is on PATH, else
# from System32, which is not on PATH when WSL runs without appendWindowsPath. Fails when neither works.
win_system32_bin() {
    if command -v "$1" &>/dev/null; then
        printf '%s\n' "$1"
    elif [[ "$1" != */* && -x "/mnt/c/Windows/System32/$1" ]]; then
        printf '%s\n' "/mnt/c/Windows/System32/$1"
    else
        return 1
    fi
}

# Prints the Windows PIDs (space-separated) of running processes whose image is named $1
# (e.g. Code.exe, case-insensitive); empty when none runs. TASKLIST_BIN overrides tasklist.exe.
# When APPLICATIONS_DIR or WINDOWS_APPS_DIR points elsewhere (unit tests), the host is probed
# only through TASKLIST_BIN.
windows_pids_of() {
    local name="$1" bin="${TASKLIST_BIN:-}" out
    if [[ -z "$bin" ]]; then
        [[ -n "${APPLICATIONS_DIR:-}${WINDOWS_APPS_DIR:-}" ]] && return 0
        bin="tasklist.exe"
    fi
    bin="$(win_system32_bin "$bin")" || return 0
    out="$("$bin" /FO CSV /NH </dev/null 2>/dev/null | tr -d '\r' || true)"
    awk -F'","' -v n="$name" 'tolower(substr($1, 2)) == tolower(n) { printf "%s%s", sep, $2; sep = " " }' <<<"$out"
}
# Prints the PIDs (space-separated) of running processes whose program lies inside app bundle $1
# (e.g. /Applications/Ghostty.app); empty when none runs or the bundle is missing. Helpers inside
# the bundle (Contents/Frameworks, XPC services) count too. PS_BIN overrides ps (tests).
app_pids() {
    local dir out
    dir="$(cd -P -- "$1" 2>/dev/null && pwd)" || return 0
    out="$("${PS_BIN:-ps}" -axww -o pid= -o comm= 2>/dev/null || true)"
    awk -v d="$dir/" '{ pid = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if (index($0, d) == 1) { printf "%s%s", sep, pid; sep = " " } }' <<<"$out"
}

# True when one of the PIDs in $1 (space-separated) is this shell or one of its ancestors: the app
# hosts the terminal this command runs in (Ghostty, the VS Code terminal). PS_BIN overrides ps.
pids_host_this_shell() {
    local pids=" $1 " pid="$$" parent i
    for ((i = 0; i < 64 && pid > 1; i++)); do
        [[ "$pids" == *" $pid "* ]] && return 0
        parent="$("${PS_BIN:-ps}" -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" || return 1
        [[ -n "$parent" && "$parent" != "$pid" ]] || return 1
        pid="$parent"
    done
    return 1
}
# Seconds to wait for an app to exit after a normal quit, and again after a forced one.
QUIT_WAIT_SECONDS="${QUIT_WAIT_SECONDS:-10}"

# Prints the bundle id of app bundle $1 from its Info.plist; empty when it cannot be read.
app_bundle_id() {
    "${PLISTBUDDY_BIN:-/usr/libexec/PlistBuddy}" -c "Print :CFBundleIdentifier" "$1/Contents/Info.plist" 2>/dev/null || true
}

# Waits up to QUIT_WAIT_SECONDS for the PIDs printed by command "$@" to disappear.
wait_until_gone() {
    local i
    for ((i = 0; i < QUIT_WAIT_SECONDS * 4; i++)); do
        [[ -z "$("$@")" ]] && return 0
        sleep 0.25
    done
    [[ -z "$("$@")" ]]
}
# Quits running app $1 (bundle at $2): a normal quit through AppleScript first, which lets the app
# close cleanly, then SIGTERM, then SIGKILL. OSASCRIPT_BIN overrides osascript (tests).
quit_app() {
    local key="$1" app="$2" bid pids
    bid="$(app_bundle_id "$app")"
    printf "  → Quitting %s...\n" "$key"
    if [[ -n "$bid" ]]; then
        "${OSASCRIPT_BIN:-osascript}" -e "tell application id \"$bid\" to quit" </dev/null >/dev/null 2>&1 || true
        wait_until_gone app_pids "$app" && return 0
        printf "  → %s did not quit; stopping it...\n" "$key"
    fi
    pids="$(app_pids "$app")"
    # shellcheck disable=SC2086 # one argument per PID
    [[ -n "$pids" ]] && kill -TERM $pids 2>/dev/null || true
    wait_until_gone app_pids "$app" && return 0
    printf "  → %s did not stop; forcing it to quit...\n" "$key"
    pids="$(app_pids "$app")"
    # shellcheck disable=SC2086 # one argument per PID
    [[ -n "$pids" ]] && kill -KILL $pids 2>/dev/null || true
    wait_until_gone app_pids "$app" && return 0
    printf "  ❌  Could not quit %s; quit it yourself, then run the command again\n" "$key" >&2
    return 1
}

# Closes Windows app $1 (a display name) whose image is $2: a graceful close first, then a forced
# one. An app that runs elevated refuses a plain taskkill, so the forced close is retried through
# gsudo.exe. Fails when the app still runs. TASKKILL_BIN overrides taskkill.exe.
close_windows_app() {
    local name="$1" image="$2" taskkill_bin gsudo_bin=""
    taskkill_bin="$(win_system32_bin "${TASKKILL_BIN:-taskkill.exe}")" || taskkill_bin=taskkill.exe
    printf "  → Closing %s (%s)...\n" "$name" "$image"
    "$taskkill_bin" /IM "$image" </dev/null >/dev/null 2>&1 || true
    wait_until_gone windows_pids_of "$image" && return 0
    printf "  → %s did not close; forcing it to quit...\n" "$name"
    "$taskkill_bin" /F /T /IM "$image" </dev/null >/dev/null 2>&1 || true
    wait_until_gone windows_pids_of "$image" && return 0
    if gsudo_bin="$(find_gsudo_bin)"; then
        printf "  → Forcing %s to quit with gsudo.exe (it may run elevated)...\n" "$name"
        "$gsudo_bin" taskkill /F /T /IM "$image" </dev/null >/dev/null 2>&1 || true
        wait_until_gone windows_pids_of "$image" && return 0
    fi
    return 1
}

# Run a PowerShell snippet non-interactively with stdin closed and CR stripped so WSL2 subshells never hang.
run_pwsh() {
    command -v powershell.exe &>/dev/null || return 1
    powershell.exe -NoProfile -NonInteractive -InputFormat None -Command "$1" </dev/null 2>/dev/null | tr -d '\r'
}

# Locate Windows Terminal settings.json (store, preview, or unpackaged install) from WSL.
find_windows_terminal_settings() {
    if [[ -n "${WT_SETTINGS_PATH:-}" ]]; then
        [[ -f "$WT_SETTINGS_PATH" ]] && printf '%s\n' "$WT_SETTINGS_PATH"
        return
    fi
    local wh candidate
    wh="$(resolve_win_home 2>/dev/null)" || return 1
    for candidate in \
        "$wh/AppData/Local/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json" \
        "$wh/AppData/Local/Packages/Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe/LocalState/settings.json" \
        "$wh/AppData/Local/Microsoft/Windows Terminal/settings.json"; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

# Locate Docker Desktop settings (settings-store.json on 4.34+, settings.json before) from WSL.
find_docker_settings() {
    if [[ -n "${DOCKER_SETTINGS_PATH:-}" ]]; then
        [[ -f "$DOCKER_SETTINGS_PATH" ]] && printf '%s\n' "$DOCKER_SETTINGS_PATH"
        return
    fi
    local wh candidate
    wh="$(resolve_win_home 2>/dev/null)" || return 1
    for candidate in "$wh/AppData/Roaming/Docker/settings-store.json" "$wh/AppData/Roaming/Docker/settings.json"; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

# Locate winget.exe across WSL PATH and the Windows user's AppData\Local\Microsoft\WindowsApps.
find_winget_bin() {
    if [[ -n "${WINGET_BIN:-}" && -x "${WINGET_BIN}" ]]; then
        printf '%s\n' "$WINGET_BIN"
        return 0
    fi
    if command -v winget.exe &>/dev/null; then
        command -v winget.exe
        return 0
    fi
    if command -v winget &>/dev/null; then
        command -v winget
        return 0
    fi
    local win_home=""
    win_home="$(resolve_win_home 2>/dev/null || true)"
    if [[ -n "$win_home" && -x "$win_home/AppData/Local/Microsoft/WindowsApps/winget.exe" ]]; then
        printf '%s\n' "$win_home/AppData/Local/Microsoft/WindowsApps/winget.exe"
        return 0
    fi
    return 1
}

# Print a Windows executable path in the form an elevated Windows process can start.
# gsudo.exe / sudo.exe get their command as a plain argument, which WSL does not translate:
# a /mnt/c/... path fails there with "Access is denied." while gsudo still exits 0.
# /mnt/<drive>/ paths become C:\...; other values (bare names, test shims) print unchanged.
win_exe_arg() {
    local path="$1"
    if [[ "$path" =~ ^/mnt/[a-zA-Z]/ ]] && command -v wslpath &>/dev/null; then
        wslpath -w "$path" 2>/dev/null && return 0
    fi
    printf '%s\n' "$path"
}

# Locate gsudo.exe across WSL PATH and standard Windows Program Files / WinGet install paths.
find_gsudo_bin() {
    if [[ -n "${GSUDO_BIN:-}" && -x "${GSUDO_BIN}" ]]; then
        printf '%s\n' "$GSUDO_BIN"
        return 0
    fi
    if command -v gsudo.exe &>/dev/null; then
        command -v gsudo.exe
        return 0
    fi
    local win_home=""
    win_home="$(resolve_win_home 2>/dev/null || true)"
    local candidate
    for candidate in \
        "/mnt/c/Program Files/gsudo/Current/gsudo.exe" \
        "/mnt/c/Program Files (x86)/gsudo/gsudo.exe" \
        ${win_home:+"$win_home/AppData/Local/Microsoft/WinGet/Links/gsudo.exe"} \
        ${win_home:+"$win_home/AppData/Local/Programs/gsudo/gsudo.exe"}; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

# Locate op.exe, the 1Password CLI of the Windows host: on PATH, or where its installers put it.
# An installer changes the PATH of Windows, and a WSL session that started before it keeps the
# old one, so a CLI that rigz setup installed a moment ago is not on PATH yet.
find_op_exe() {
    if command -v op.exe &>/dev/null; then
        command -v op.exe
        return 0
    fi
    platform_has_windows_host || return 1
    local win_home=""
    win_home="$(resolve_win_home 2>/dev/null || true)"
    local candidate
    # The Links alias of winget is a Windows symlink that WSL cannot stat, so the folder of the
    # package is probed.
    for candidate in \
        "/mnt/c/Program Files/1Password CLI/op.exe" \
        ${win_home:+"$win_home"/AppData/Local/Microsoft/WinGet/Packages/AgileBits.1Password.CLI_*/op.exe} \
        ${win_home:+"$win_home/AppData/Local/1Password CLI/op.exe"}; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

# Locate the code command of VS Code: on PATH, in the app of macOS, or in the install on the
# Windows host, for all users or for one. A WSL session that is older than the install has no
# code on PATH, and winget installs for one user.
find_code_cli() {
    if command -v code &>/dev/null; then
        command -v code
        return 0
    fi
    local win_home="" candidate
    platform_has_windows_host && win_home="$(resolve_win_home 2>/dev/null || true)"
    for candidate in \
        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" \
        "/mnt/c/Program Files/Microsoft VS Code/bin/code" \
        ${win_home:+"$win_home/AppData/Local/Programs/Microsoft VS Code/bin/code"}; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}
# Docker Sandbox name for an agent and workspace: sbx-<agent>-<folder>-<hash6>.
# The path hash keeps ~/work/api and ~/oss/api in separate sandboxes.
sbx_sandbox_name() {
    local agent="$1" dir="$2" slug hash
    slug="$(basename "$dir" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | sed -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')"
    hash="$(printf '%s' "$dir" | sha256_stdin | cut -c1-6)"
    printf 'sbx-%s-%s-%s\n' "$agent" "${slug:-repo}" "$hash"
}

# How an agent signs in inside its sandbox; the sign-in stays in that sandbox until rigz sbx clean.
sbx_sign_in_hint() {
    case "$1" in
        claude)  echo "run /login in Claude Code (Claude subscription)" ;;
        codex)   echo "in another terminal run: sbx exec -it $2 codex login --device-auth (the browser callback cannot reach the VM)" ;;
        agy)     echo "choose '1. Google OAuth', open the URL in your host browser, and paste the code back" ;;
        copilot) echo "run /login in Copilot CLI (device code flow)" ;;
    esac
}
# The command that installs the Docker Sandboxes CLI (sbx) on this system.
sbx_install_hint() {
    if platform_is_macos; then
        echo "brew trust --cask docker/tap/sbx && brew install docker/tap/sbx"
    else
        echo "rigz sbx doctor -i"
    fi
}

# True when a claude binary path is the unplaced 500-byte npm postinstall shell stub rather than the native binary.
is_claude_postinstall_stub() {
    local claude_bin="$1"
    [[ -n "$claude_bin" && -f "$claude_bin" ]] || return 1
    # bash reads the start of the file by itself, up to the first NUL byte: a native binary has
    # one in its first bytes, the stub has none. With two programs and a pipe (head and grep),
    # the answer was "no" for a stub once in many runs on a runner of CI, and nothing said why.
    local start=""
    IFS= read -r -d '' -n 512 start < "$claude_bin" 2>/dev/null || true
    [[ "$start" == *"claude native binary not installed"* ]]
}

# Repair @anthropic-ai/claude-code without executing npm postinstall/install.cjs scripts:
# directly links or copies the extracted optionalDependency binary over the 500-byte stub in bin/claude.exe.
ensure_claude_native_binary() {
    local claude_bin
    claude_bin="$(command -v claude 2>/dev/null || true)"
    [[ -n "$claude_bin" ]] || return 1
    if ! is_claude_postinstall_stub "$claude_bin"; then
        return 0
    fi
    local pkg_dir="" dest=""
    if command -v readlink &>/dev/null; then
        dest="$(readlink -f "$claude_bin" 2>/dev/null || true)"
        [[ -n "$dest" ]] && pkg_dir="$(cd -- "$(dirname -- "$dest")/.." 2>/dev/null && pwd || true)"
    fi
    if [[ -z "$pkg_dir" || ! -d "$pkg_dir" ]] && command -v npm &>/dev/null; then
        local npm_root
        npm_root="$(npm root -g 2>/dev/null || true)"
        [[ -n "$npm_root" ]] && pkg_dir="$npm_root/@anthropic-ai/claude-code"
        [[ -z "$dest" && -n "$pkg_dir" ]] && dest="$pkg_dir/bin/claude.exe"
    fi
    [[ -n "$pkg_dir" && -n "$dest" ]] || return 1
    local os_name cpu_name plat_pkg src=""
    # The words of the npm packages: darwin for macOS, x64 for amd64.
    case "$(platform_os)" in
        macos) os_name="darwin" ;;
        linux) os_name="linux" ;;
        *)     return 1 ;;
    esac
    case "$(platform_arch)" in
        amd64) cpu_name="x64" ;;
        arm64) cpu_name="arm64" ;;
        *)     return 1 ;;
    esac
    plat_pkg="@anthropic-ai/claude-code-${os_name}-${cpu_name}"
    local candidate
    for candidate in \
        "$pkg_dir/node_modules/$plat_pkg/claude" \
        "$pkg_dir/../$plat_pkg/claude"; do
        if [[ -f "$candidate" ]]; then
            src="$candidate"
            break
        fi
    done
    if [[ -n "$src" ]]; then
        ln -f "$src" "$dest" 2>/dev/null || cp -f "$src" "$dest" 2>/dev/null || true
        chmod 755 "$dest" 2>/dev/null || true
    fi
    ! is_claude_postinstall_stub "$claude_bin"
}

# advice_command <command>: print the command for a line that a script shows and a hook can copy into
# its notes. It has the mark only when such a hook asks for it (try_step_notes in lib/report.sh).
advice_command() {
    if [[ -n "${RIGZ_MARK_COMMANDS:-}" ]]; then printf '{{run: %s}}' "$1"; else printf '%s' "$1"; fi
}
