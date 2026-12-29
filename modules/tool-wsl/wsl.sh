#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-wsl/wsl.sh
# Checks, applies, or bootstraps WSL2 / Ubuntu developer defaults
# (/etc/wsl.conf, systemd, Windows interop, browser shims, zsh, and Linuxbrew),
# manages the Windows-side %UserProfile%\\.wslconfig, backs up / restores the WSL home,
# and stages the fresh-machine Windows bootstrap script.

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

WSL_CONF_PATH="${WSL_CONF_PATH:-/etc/wsl.conf}"
ZSHRC="${ZSHRC:-$HOME/.zshrc}"

show_usage() {
    cat <<'EOF'
Usage: rigz tool wsl [OPTIONS]

Options:
  -c, --check      Show current WSL2 / Ubuntu developer posture (default)
  -a, --apply      Apply WSL2 developer defaults (browser shims, ~/.zshrc PATH/brew, wsl.conf)
  -b, --bootstrap  Install Ubuntu apt prerequisites (zsh, build-essential, bwrap), Linuxbrew, just, and set zsh
  -w, --wslconfig  Add missing recommended keys to the Windows %UserProfile%\\.wslconfig (never overwrites existing keys)
  -B, --backup     Archive the WSL home (ssh, git, shell, agent configs) plus repo/apt/brew manifests and bootstrap.ps1 to the Windows host
  -R, --restore <file>
                   Restore a --backup .tar.gz into $HOME and clone missing repos, or wsl --import a full .tar export
  -f, --full       With --backup, also run wsl.exe --export for a full distro image
  -d, --dest <dir> With --backup, write archives here (default: <Windows profile>/wtoolz-backup)
  -D, --distro <distro>
                   With --restore of a full .tar, the imported distro name (default: Ubuntu-restored)
  -W, --win-bootstrap
                   Stage bootstrap/bootstrap.ps1 and run it elevated on the Windows host (WSL, features, apps, fonts)
  -h, --help       Show this help message

Without options, runs --check. Set WSL_NETWORKING_MODE=mirrored (Windows 11 only) before -w to add networkingMode.
EOF
}

read_ini_key() {
    local file="$1" section="$2" key="$3" fallback="${4:-unset}"
    if [[ ! -f "$file" ]]; then
        echo "$fallback"
        return 0
    fi
    local val
    val="$(awk -v sec="[$section]" -v k="$key" '
        { sub(/\r$/, "") }
        $0 == sec { in_sec=1; next }
        /^\[/ { in_sec=0 }
        in_sec && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" {
            sub("^[[:space:]]*" k "[[:space:]]*=[[:space:]]*", "", $0)
            sub("[[:space:]]*$", "", $0)
            print $0
            exit
        }
    ' "$file" 2>/dev/null || true)"
    if [[ -n "$val" ]]; then
        echo "$val"
    else
        echo "$fallback"
    fi
}

check_wsl_defaults() {
    echo "==> Checking WSL2 / Ubuntu developer defaults..."
    ensure_brew_in_path

    if is_wsl; then
        printf "  • WSL distro (WSL_DISTRO_NAME):                          %s\n" "${WSL_DISTRO_NAME:-Ubuntu}"
    else
        echo "  ℹ️   Not running inside WSL2 (running on standard Linux/host)."
    fi

    local current_shell="${SHELL:-unknown}"
    if command -v getent >/dev/null 2>&1; then
        current_shell="$(getent passwd "${USER:-$(id -un)}" | cut -d: -f7 || echo "$current_shell")"
    fi
    printf "  • Login shell (recommended zsh):                         %s\n" "$current_shell"
    printf "  • wsl.conf [boot] systemd (recommended true):            %s\n" "$(read_ini_key "$WSL_CONF_PATH" boot systemd unset)"
    printf "  • wsl.conf [interop] enabled (recommended true):         %s\n" "$(read_ini_key "$WSL_CONF_PATH" interop enabled true)"
    local automount_opts
    automount_opts="$(read_ini_key "$WSL_CONF_PATH" automount options unset)"
    if [[ "$automount_opts" == "unset" ]]; then
        printf "  • wsl.conf [automount] options (recommended metadata):   unset (run: rigz tool wsl -a)\n"
    else
        printf "  • wsl.conf [automount] options (recommended metadata):   %s\n" "$automount_opts"
    fi

    if command -v brew >/dev/null 2>&1; then
        printf "  • Linuxbrew:                                             %s\n" "$(command -v brew)"
    else
        printf "  • Linuxbrew:                                             missing (run: rigz tool wsl -b)\n"
    fi
    check_landlock_abi

    local win_home=""
    if win_home="$(resolve_win_home 2>/dev/null)"; then
        printf "  • Windows User Profile:                                  %s\n" "$win_home"
    else
        printf "  • Windows User Profile:                                  not detected\n"
    fi

    local missing_pkgs=()
    for cmd in zsh git curl bwrap socat unzip; do
        command -v "$cmd" >/dev/null 2>&1 || missing_pkgs+=("$cmd")
    done
    if [[ ${#missing_pkgs[@]} -eq 0 ]]; then
        printf "  • Base apt CLI prerequisites:                            all present (zsh, git, curl, bwrap, socat, unzip)\n"
    else
        printf "  • Base apt CLI prerequisites:                            missing: %s\n" "${missing_pkgs[*]}"
    fi

    check_windows_host_posture

    if [[ -x "$HOME/.local/bin/open" ]]; then
        printf "  • Browser opener shim (~/.local/bin/open):               installed\n"
    else
        printf "  • Browser opener shim (~/.local/bin/open):               missing (run: rigz tool wsl -a)\n"
    fi

    if is_wsl && [[ "$WSL_CONF_PATH" == "/etc/wsl.conf" ]] && command -v powershell.exe >/dev/null 2>&1; then
        local hygiene
        hygiene="$(run_pwsh '
$sh = New-Object -ComObject WScript.Shell
$brokenLnk = 0
foreach ($d in @([Environment]::GetFolderPath("Desktop"), [Environment]::GetFolderPath("CommonDesktopDirectory"))) {
  if ($d -and (Test-Path $d)) {
    Get-ChildItem -Path $d -Filter "*.lnk" -Force -ErrorAction SilentlyContinue | ForEach-Object {
      try {
        $t = $sh.CreateShortcut($_.FullName).TargetPath
        if ($t -and -not (Test-Path $t)) { $brokenLnk++ }
      } catch {}
    }
  }
}
$deadRun = 0
$runProps = Get-ItemProperty -Path "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run" -ErrorAction SilentlyContinue
if ($runProps) {
  foreach ($p in $runProps.PSObject.Properties) {
    if ($p.Name -notmatch "^PS(Path|ParentPath|ChildName|Drive|Provider)$" -and $p.Value) {
      if ($p.Value -match "^`"?([A-Za-z]:\\[^`"]+?\.(exe|bat|cmd))") {
        if (-not (Test-Path $Matches[1])) { $deadRun++ }
      }
    }
  }
}
Write-Output "$brokenLnk|$deadRun"
' || true)"
        if [[ "$hygiene" =~ ^([0-9]+)\|([0-9]+)$ ]]; then
            local broken_lnk="${BASH_REMATCH[1]}" dead_run="${BASH_REMATCH[2]}"
            if [[ "$broken_lnk" -eq 0 ]]; then
                printf "  • Windows Desktop shortcuts:                             all valid\n"
            else
                printf "  • Windows Desktop shortcuts:                             %s broken shortcut(s) (run: rigz tool wsl -a)\n" "$broken_lnk"
            fi
            if [[ "$dead_run" -eq 0 ]]; then
                printf "  • Windows HKCU Startup (Run) entries:                    all valid\n"
            else
                printf "  • Windows HKCU Startup (Run) entries:                    %s dead entry/entries (run: rigz tool wsl -a)\n" "$dead_run"
            fi
        fi
    fi
}

install_browser_shims() {
    mkdir -p "$HOME/.local/bin"
    cat > "$HOME/.local/bin/open" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
target="${1:-}"
if [[ -z "$target" ]]; then
    echo "Usage: open <url-or-path>" >&2
    exit 1
fi
if command -v wslview >/dev/null 2>&1; then
    exec wslview "$target"
elif command -v powershell.exe >/dev/null 2>&1; then
    exec powershell.exe -NoProfile -NonInteractive -Command "Start-Process '$target'" >/dev/null 2>&1
elif command -v cmd.exe >/dev/null 2>&1; then
    exec cmd.exe /c start "" "$target" >/dev/null 2>&1
elif [[ -x /usr/bin/xdg-open ]]; then
    exec /usr/bin/xdg-open "$target"
else
    echo "❌ Could not find a browser opener (wslview, powershell.exe, or /usr/bin/xdg-open)." >&2
    exit 1
fi
SHIM
    chmod +x "$HOME/.local/bin/open"

    if [[ ! -x /usr/bin/xdg-open ]] && [[ ! -e "$HOME/.local/bin/xdg-open" ]]; then
        ln -sf "$HOME/.local/bin/open" "$HOME/.local/bin/xdg-open"
    fi
}

ensure_zshrc_wsl_config() {
    touch "$ZSHRC"
    local marker_start="# >>> wtoolz wsl configuration >>>"
    if ! grep -qF "$marker_start" "$ZSHRC" 2>/dev/null; then
        cat >> "$ZSHRC" <<'ZEOF'

# >>> wtoolz wsl configuration >>>
typeset -U path PATH
export PATH="$HOME/.local/bin:$PATH"
if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]]; then
    eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
elif [[ -x "$HOME/.linuxbrew/bin/brew" ]]; then
    eval "$("$HOME/.linuxbrew/bin/brew" shellenv)"
fi
# <<< wtoolz wsl configuration <<<
ZEOF
    fi
}

apply_wsl_defaults() {
    echo "==> Applying WSL2 / Ubuntu developer defaults..."
    install_browser_shims
    echo "  ✅  Installed browser opener shim at ~/.local/bin/open."

    ensure_zshrc_wsl_config
    echo "  ✅  Configured Linuxbrew shellenv and PATH deduplication in $ZSHRC."

    if is_wsl && [[ "$WSL_CONF_PATH" == "/etc/wsl.conf" ]] && command -v powershell.exe >/dev/null 2>&1; then
        run_pwsh '
$sh = New-Object -ComObject WScript.Shell
$d = [Environment]::GetFolderPath("Desktop")
if ($d -and (Test-Path $d)) {
  Get-ChildItem -Path $d -Filter "*.lnk" -Force -ErrorAction SilentlyContinue | ForEach-Object {
    try {
      $t = $sh.CreateShortcut($_.FullName).TargetPath
      if ($t -and -not (Test-Path $t)) {
        Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
      }
    } catch {}
  }
}
$rk = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
$runProps = Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue
if ($runProps) {
  foreach ($p in $runProps.PSObject.Properties) {
    if ($p.Name -notmatch "^PS(Path|ParentPath|ChildName|Drive|Provider)$" -and $p.Value) {
      if ($p.Value -match "^`"?([A-Za-z]:\\[^`"]+?\.(exe|bat|cmd))") {
        if (-not (Test-Path $Matches[1])) {
          Remove-ItemProperty -Path $rk -Name $p.Name -ErrorAction SilentlyContinue
        }
      }
    }
  }
}
' >/dev/null || true
    fi

    # If WSL_CONF_PATH is writable (e.g., in tests or root), update directly;
    # otherwise check if /etc/wsl.conf already has metadata/systemd or offer instructions.
    local desired_wsl_conf
    desired_wsl_conf="$(cat <<'WEOF'
[boot]
systemd=true

[interop]
enabled=true
appendWindowsPath=true

[automount]
enabled=true
options="metadata,umask=22,fmask=11"
WEOF
)"
    if [[ -w "$WSL_CONF_PATH" ]] || [[ -w "$(dirname "$WSL_CONF_PATH")" ]]; then
        if [[ ! -f "$WSL_CONF_PATH" ]]; then
            printf "%s\n" "$desired_wsl_conf" > "$WSL_CONF_PATH"
        else
            if ! grep -q '^\[boot\]' "$WSL_CONF_PATH" 2>/dev/null; then
                printf "\n[boot]\nsystemd=true\n" >> "$WSL_CONF_PATH"
            fi
            if ! grep -q '^\[interop\]' "$WSL_CONF_PATH" 2>/dev/null; then
                printf "\n[interop]\nenabled=true\nappendWindowsPath=true\n" >> "$WSL_CONF_PATH"
            fi
            if ! grep -q '^\[automount\]' "$WSL_CONF_PATH" 2>/dev/null; then
                printf "\n[automount]\nenabled=true\noptions=\"metadata,umask=22,fmask=11\"\n" >> "$WSL_CONF_PATH"
            elif ! grep -q "options=.*metadata" "$WSL_CONF_PATH" 2>/dev/null; then
                sed_in_place '/^\[automount\]/a\
options="metadata,umask=22,fmask=11"' "$WSL_CONF_PATH"
            fi
        fi
        echo "  ✅  Updated $WSL_CONF_PATH with systemd, interop, and automount metadata."
    else
        if grep -q "options=.*metadata" "$WSL_CONF_PATH" 2>/dev/null; then
            echo "  ✅  $WSL_CONF_PATH already configures automount metadata."
        elif command -v sudo >/dev/null 2>&1; then
            echo "  🔑 Updating $WSL_CONF_PATH as root..."
            local tmp_wsl_conf
            tmp_wsl_conf="$(mktemp)"
            if [[ -f "$WSL_CONF_PATH" ]]; then
                cat "$WSL_CONF_PATH" > "$tmp_wsl_conf"
                if ! grep -q '^\[boot\]' "$tmp_wsl_conf" 2>/dev/null; then
                    printf "\n[boot]\nsystemd=true\n" >> "$tmp_wsl_conf"
                fi
                if ! grep -q '^\[interop\]' "$tmp_wsl_conf" 2>/dev/null; then
                    printf "\n[interop]\nenabled=true\nappendWindowsPath=true\n" >> "$tmp_wsl_conf"
                fi
                if ! grep -q '^\[automount\]' "$tmp_wsl_conf" 2>/dev/null; then
                    printf "\n[automount]\nenabled=true\noptions=\"metadata,umask=22,fmask=11\"\n" >> "$tmp_wsl_conf"
                elif ! grep -q "options=.*metadata" "$tmp_wsl_conf" 2>/dev/null; then
                    sed_in_place '/^\[automount\]/a\
options="metadata,umask=22,fmask=11"' "$tmp_wsl_conf"
                fi
            else
                printf "%s\n" "$desired_wsl_conf" > "$tmp_wsl_conf"
            fi
            run_elevated cp "$tmp_wsl_conf" "$WSL_CONF_PATH"
            run_elevated chmod 644 "$WSL_CONF_PATH"
            rm -f "$tmp_wsl_conf"
            echo "  ✅  Updated $WSL_CONF_PATH with systemd, interop, and automount metadata."
        else
            echo "  ℹ️   To enable chmod/chown metadata on /mnt/c, run: rigz tool wsl -a"
        fi
    fi
}

bootstrap_wsl() {
    echo "==> Bootstrapping WSL2 / Ubuntu developer prerequisites..."

    local apt_pkgs=(zsh build-essential procps curl file git bubblewrap socat unzip)
    local missing_apt=()
    for cmd_pkg in "zsh:zsh" "gcc:build-essential" "ps:procps" "curl:curl" "file:file" "git:git" "bwrap:bubblewrap" "socat:socat" "unzip:unzip"; do
        local cmd="${cmd_pkg%%:*}"
        local pkg="${cmd_pkg#*:}"
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing_apt+=("$pkg")
        fi
    done

    if [[ ${#missing_apt[@]} -gt 0 ]]; then
        echo "  📦 Installing missing Ubuntu packages via apt: ${missing_apt[*]}"
        run_elevated apt-get update
        run_elevated apt-get install -y "${apt_pkgs[@]}"
    else
        echo "  ✅  All base Ubuntu apt packages are already installed."
    fi

    ensure_brew_in_path
    if ! command -v brew >/dev/null 2>&1; then
        echo "  🍺 Installing Homebrew on Linux (Linuxbrew)..."
        # NONINTERACTIVE makes the installer use `sudo -n`, which fails unless sudo credentials are
        # cached. One elevated command gets them: rigz asks for the password in the terminal.
        run_elevated true
        # The installer is pinned in data/downloads.json: a commit of Homebrew/install and a sha256.
        local brew_installer
        brew_installer="$(fetch_pinned homebrew-install)"
        NONINTERACTIVE=1 /bin/bash "$brew_installer"
        ensure_brew_in_path
    else
        echo "  ✅  Linuxbrew is already installed at $(command -v brew)."
    fi
    # just runs `just setup`, which installs the rigz shim; a fresh distro has neither.
    if ! command -v just >/dev/null 2>&1; then
        echo "  🍺 Installing just..."
        brew install just
    fi

    apply_wsl_defaults

    if command -v zsh >/dev/null 2>&1; then
        local zsh_bin
        zsh_bin="$(command -v zsh)"
        local current_shell=""
        if command -v getent >/dev/null 2>&1; then
            current_shell="$(getent passwd "${USER:-$(id -un)}" | cut -d: -f7 || true)"
        fi
        if [[ "$current_shell" != "$zsh_bin" ]]; then
            echo "  🐚 Setting login shell to $zsh_bin..."
            chsh -s "$zsh_bin" || echo "  ⚠️   Could not run chsh automatically; run: chsh -s $zsh_bin"
        else
            echo "  ✅  Login shell is already $zsh_bin."
        fi
    fi
}

# Windows build number of the host (e.g. 19045 = Windows 10 22H2, 22631 = Windows 11 23H2).
win_build() {
    if [[ -n "${WIN_BUILD:-}" ]]; then
        printf '%s\n' "$WIN_BUILD"
        return 0
    fi
    local b
    b="$(run_pwsh '[Environment]::OSVersion.Version.Build' || true)"
    [[ "$b" =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "$b"
}

wslconfig_path() {
    if [[ -n "${WSLCONFIG_PATH:-}" ]]; then
        printf '%s\n' "$WSLCONFIG_PATH"
        return 0
    fi
    local wh
    wh="$(resolve_win_home)" || return 1
    printf '%s\n' "$wh/.wslconfig"
}

# Set key=value under [section] only when the key is absent. Returns 1 when it was already set.
ini_ensure_key() {
    local file="$1" section="$2" key="$3" value="$4"
    [[ -f "$file" ]] || : > "$file"
    [[ "$(read_ini_key "$file" "$section" "$key" unset)" == "unset" ]] || return 1
    if grep -qxF "[$section]" <<<"$(tr -d '\r' < "$file")"; then
        awk -v sec="[$section]" -v line="$key=$value" '
            { sub(/\r$/, "") }
            { print }
            $0 == sec && !done { print line; done = 1 }
        ' "$file" > "$file.rigz-tmp" && mv "$file.rigz-tmp" "$file"
    else
        printf '\n[%s]\n%s=%s\n' "$section" "$key" "$value" >> "$file"
    fi
}

# Recommended .wslconfig keys as "section key value" lines. Win11-only keys are skipped on older builds.
wslconfig_recommended() {
    local build=""
    build="$(win_build 2>/dev/null || true)"
    echo "wsl2 localhostForwarding true"
    if [[ -z "$build" || "$build" -ge 22000 ]]; then
        echo "experimental autoMemoryReclaim gradual"
        echo "experimental sparseVhd true"
        if [[ -n "${WSL_NETWORKING_MODE:-}" ]]; then
            echo "wsl2 networkingMode ${WSL_NETWORKING_MODE}"
        fi
    fi
}

apply_wslconfig() {
    echo "==> Applying Windows .wslconfig defaults..."
    local cfg
    if ! cfg="$(wslconfig_path)"; then
        echo "  ⚠️   Windows user profile not detected; cannot manage .wslconfig." >&2
        return 1
    fi
    local section key value added=0
    while read -r section key value; do
        [[ -n "$section" ]] || continue
        if ini_ensure_key "$cfg" "$section" "$key" "$value"; then
            echo "  ✅  Added [$section] $key=$value"
            added=1
        else
            echo "  ✅  [$section] $key already set ($(read_ini_key "$cfg" "$section" "$key"))"
        fi
    done < <(wslconfig_recommended)
    echo "  ℹ️   $cfg"
    if [[ "$added" -eq 1 ]]; then
        echo "  ℹ️   Run 'wsl.exe --shutdown' from Windows to apply the new settings."
    fi
}

windows_font_present() {
    local wh="${1:-}"
    [[ -f "/mnt/c/Windows/Fonts/MesloLGS NF Regular.ttf" ]] && return 0
    [[ -n "$wh" && -f "$wh/AppData/Local/Microsoft/Windows/Fonts/MesloLGS NF Regular.ttf" ]]
}

# Print the installed WSL package version (e.g. 3.0.5) from `wsl.exe --version`.
# The output is UTF-16 and its labels are localized, so match the version pattern, not the label.
# Returns 1 when `wsl.exe --version` fails: the old inbox WSL (Windows optional feature) lacks it.
installed_wsl_version() {
    if [[ -n "${WSL_INSTALLED_VERSION:-}" ]]; then
        printf '%s\n' "$WSL_INSTALLED_VERSION"
        return 0
    fi
    command -v wsl.exe >/dev/null 2>&1 || return 2
    local out v
    out="$(timeout 20 wsl.exe --version </dev/null 2>/dev/null | tr -d '\0\r')" || return 1
    v="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?' <<<"$out" | head -n1)"
    [[ -n "$v" ]] || return 1
    # 3.0.5.0 -> 3.0.5, to match the GitHub release tag.
    [[ "$v" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.0$ ]] && v="${BASH_REMATCH[1]}"
    printf '%s\n' "$v"
}

# Print "<latest stable> <newer pre-release or ->" for microsoft/WSL.
# Cached for a day: the unauthenticated GitHub API allows 60 requests an hour.
# WSL_LATEST_VERSION ("<stable> [<pre>]" or "offline") skips the network, for tests.
latest_wsl_versions() {
    if [[ -n "${WSL_LATEST_VERSION:-}" ]]; then
        [[ "$WSL_LATEST_VERSION" != "offline" ]] || return 1
        local s p
        read -r s p <<<"$WSL_LATEST_VERSION"
        printf '%s %s\n' "$s" "${p:--}"
        return 0
    fi
    command -v jq >/dev/null 2>&1 || return 1
    local cache="${XDG_STATE_HOME:-$HOME/.local/state}/rigz/modules/tool-wsl/wsl-latest"
    if [[ -s "$cache" && -n "$(find "$cache" -mmin -1440 2>/dev/null)" ]]; then
        cat "$cache"
        return 0
    fi
    local json line
    json="$(curl -fsSL --max-time 5 -H 'Accept: application/vnd.github+json' \
        'https://api.github.com/repos/microsoft/WSL/releases?per_page=10' 2>/dev/null)" || return 1
    # Releases come newest first: the first stable tag, plus the newest tag when it is a pre-release.
    line="$(jq -r '
        ([.[] | select(.prerelease | not) | .tag_name][0] // empty) as $s
        | (if (.[0].prerelease // false) then .[0].tag_name else "-" end) as $p
        | "\($s) \($p)"' <<<"$json" 2>/dev/null)" || return 1
    [[ "$line" =~ ^[0-9] ]] || return 1
    mkdir -p "$(dirname "$cache")"
    printf '%s\n' "$line" > "$cache"
    printf '%s\n' "$line"
}

# True when version $1 is older than version $2.
version_lt() {
    [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" == "$1" ]]
}

check_wsl_version() {
    local installed rc=0
    installed="$(installed_wsl_version)" || rc=$?
    if [[ $rc -eq 2 ]]; then
        return 0
    elif [[ $rc -ne 0 ]]; then
        printf "  • WSL version:                                           inbox WSL, no --version (run from Windows: wsl --update)\n"
        return 0
    fi

    local stable="" pre=""
    if ! read -r stable pre < <(latest_wsl_versions 2>/dev/null); then
        printf "  • WSL version:                                           %s (latest unknown, offline)\n" "$installed"
        return 0
    fi
    local note=""
    if [[ -n "$pre" && "$pre" != "-" ]] && version_lt "$installed" "$pre"; then
        note="; pre-release $pre: wsl --update --pre-release"
    fi
    if version_lt "$installed" "$stable"; then
        printf "  • WSL version:                                           %s (%s available; run from Windows: wsl --update, then wsl --shutdown%s)\n" "$installed" "$stable" "$note"
    else
        printf "  • WSL version:                                           %s (latest stable%s)\n" "$installed" "$note"
    fi
}

# Print the kernel's Landlock ABI version, or nothing when Landlock is unavailable.
landlock_abi() {
    if [[ -n "${LANDLOCK_ABI:-}" ]]; then
        printf '%s\n' "$LANDLOCK_ABI"
        return 0
    fi
    command -v python3 >/dev/null 2>&1 || return 1
    # landlock_create_ruleset(NULL, 0, LANDLOCK_CREATE_RULESET_VERSION) is syscall 444 on every architecture.
    python3 -I -c 'import ctypes; v = ctypes.CDLL(None, use_errno=True).syscall(444, None, 0, 1); print(v if v > 0 else "")' 2>/dev/null
}

check_landlock_abi() {
    local abi
    abi="$(landlock_abi || true)"
    if [[ -z "$abi" ]]; then
        printf "  • Landlock ABI (Homebrew build sandbox):                 unavailable\n"
    elif [[ "$abi" -lt 10 ]]; then
        printf "  • Landlock ABI (Homebrew build sandbox):                 %s (10+ blocks UDP too; brew warns until the kernel catches up)\n" "$abi"
    else
        printf "  • Landlock ABI (Homebrew build sandbox):                 %s\n" "$abi"
    fi
}

check_windows_host_posture() {
    local build=""
    if build="$(win_build 2>/dev/null)"; then
        if [[ "$build" -ge 22000 ]]; then
            printf "  • Windows build:                                         %s (Windows 11)\n" "$build"
        else
            printf "  • Windows build:                                         %s (Windows 10, Windows 11 recommended)\n" "$build"
        fi
    fi

    local cfg
    if cfg="$(wslconfig_path 2>/dev/null)"; then
        if [[ -f "$cfg" ]]; then
            printf "  • Windows .wslconfig:                                    present (%s)\n" "$cfg"
        else
            printf "  • Windows .wslconfig:                                    missing (run: rigz tool wsl -w)\n"
        fi
        if [[ -f "$cfg" ]]; then
            local section key value missing=()
            while read -r section key value; do
                [[ -n "$section" ]] || continue
                [[ "$(read_ini_key "$cfg" "$section" "$key" unset)" != "unset" ]] || missing+=("$key")
            done < <(wslconfig_recommended)
            if [[ ${#missing[@]} -gt 0 ]]; then
                printf "  • .wslconfig recommended keys:                           missing: %s (run: rigz tool wsl -w)\n" "${missing[*]}"
            fi
        fi
    fi

    if is_wsl; then
        check_wsl_version
        local wh=""
        wh="$(resolve_win_home 2>/dev/null || true)"
        if windows_font_present "$wh"; then
            printf "  • Windows MesloLGS NF font (Powerlevel10k):              installed\n"
        else
            printf "  • Windows MesloLGS NF font (Powerlevel10k):              missing (run: rigz tool omz -f)\n"
        fi
        local wt_settings="" wt_face=""
        if wt_settings="$(find_windows_terminal_settings 2>/dev/null)" && command -v python3 >/dev/null 2>&1; then
            wt_face="$(python3 -I "$RIGZ_LIB/settings_json.py" terminal-get "$wt_settings" 2>/dev/null || true)"
            if [[ "$wt_face" == "MesloLGS NF" ]]; then
                printf "  • Windows Terminal default font:                         MesloLGS NF\n"
            else
                printf "  • Windows Terminal default font:                         %s (run: rigz tool omz -f)\n" "${wt_face:-unknown}"
            fi
        fi
        if command -v gsudo.exe >/dev/null 2>&1 || find_gsudo_bin >/dev/null 2>&1; then
            printf "  • Windows elevation (gsudo.exe):                         present\n"
        elif command -v sudo.exe >/dev/null 2>&1; then
            printf "  • Windows elevation (gsudo.exe):                         missing; built-in sudo.exe fallback (run: rigz apps install -k gsudo)\n"
        else
            printf "  • Windows elevation (gsudo.exe):                         missing (run: rigz apps install -k gsudo)\n"
        fi
    fi
}

BACKUP_HOME_PATHS=(
    .ssh .gitconfig .config/git .config/gh .config/op .zshrc .zprofile .p10k.zsh
    .claude .codex .gemini .agents .aws .kube .npmrc .local/bin
)

backup_dest_dir() {
    local wh
    if [[ -n "${1:-}" ]]; then
        printf '%s\n' "$1"
    elif [[ -n "${WSL_BACKUP_DIR:-}" ]]; then
        printf '%s\n' "$WSL_BACKUP_DIR"
    elif wh="$(resolve_win_home 2>/dev/null)"; then
        printf '%s\n' "$wh/wtoolz-backup"
    else
        printf '%s\n' "$HOME/wtoolz-backup"
    fi
}

# Write repos.tsv (path-relative-to-HOME <TAB> origin) and warn about work that exists only on this machine.
write_repo_manifest() {
    local out="$1" root="${WSL_REPOS_ROOT:-$HOME/projects}" gitdir repo rel origin dirty ahead
    : > "$out"
    [[ -d "$root" ]] || return 0
    while IFS= read -r gitdir; do
        repo="$(dirname "$gitdir")"
        rel="${repo#"$HOME"/}"
        origin="$(git -C "$repo" remote get-url origin 2>/dev/null || true)"
        dirty="$(git -C "$repo" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
        ahead="$(git -C "$repo" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)"
        printf '%s\t%s\n' "$rel" "$origin" >> "$out"
        if [[ -z "$origin" ]]; then
            echo "  ⚠️   $rel has no origin remote; only the full export (--full) preserves it." >&2
        elif [[ "$dirty" != "0" || "$ahead" != "0" ]]; then
            echo "  ⚠️   $rel has $dirty uncommitted file(s) and $ahead unpushed commit(s); commit and push before reinstalling." >&2
        fi
    done < <(find "$root" -maxdepth 3 -name .git -prune 2>/dev/null | sort)
}

backup_wsl() {
    local dest="$1" full="$2"
    echo "==> Backing up WSL home to $dest..."
    mkdir -p "$dest"
    local stamp stage archive
    stamp="$(date +%Y%m%d-%H%M%S)"
    archive="$dest/wtoolz-home-$stamp.tar.gz"
    stage="$(mktemp -d)"
    mkdir -p "$stage/.wtoolz-backup"

    write_repo_manifest "$stage/.wtoolz-backup/repos.tsv"
    if command -v apt-mark >/dev/null 2>&1; then
        apt-mark showmanual > "$stage/.wtoolz-backup/apt-manual.txt" 2>/dev/null || true
    fi
    if command -v brew >/dev/null 2>&1; then
        brew leaves > "$stage/.wtoolz-backup/brew-leaves.txt" 2>/dev/null || true
    fi
    printf '%s\n' "${WSL_DISTRO_NAME:-unknown}" > "$stage/.wtoolz-backup/distro.txt"

    local paths=() p
    for p in "${BACKUP_HOME_PATHS[@]}"; do
        [[ -e "$HOME/$p" ]] && paths+=("$p")
    done

    (
        umask 077
        tar -czf "$archive" \
            --exclude='.claude/shell-snapshots' --exclude='.claude/statsig' --exclude='.claude/telemetry' \
            --exclude='node_modules' --exclude='.cache' \
            -C "$HOME" "${paths[@]}" -C "$stage" .wtoolz-backup
    )
    rm -rf "$stage"
    echo "  ✅  Home archive: $archive ($(du -h "$archive" | cut -f1), ${#paths[@]} paths + repo/apt/brew manifests)"
    echo "  ⚠️   The archive contains SSH keys and agent credentials; keep it off shared or synced folders."
    # A fresh Windows install has no git (and the repo may be private), so ship the bootstrap with the archive.
    cp "$RIGZ_ROOT/bootstrap/bootstrap.ps1" "$dest/bootstrap.ps1"
    echo "  ✅  Windows bootstrap:  $dest/bootstrap.ps1 (run it first on the new machine)"

    if [[ "$full" -eq 1 ]]; then
        if ! command -v wsl.exe >/dev/null 2>&1; then
            echo "  ❌  wsl.exe not found; cannot export the full distro." >&2
            return 1
        fi
        local distro="${WSL_DISTRO_NAME:-Ubuntu}" tar_path="$dest/wtoolz-distro-$stamp.tar"
        echo "  → Exporting distro $distro (this can take several minutes)..."
        wsl.exe --export "$distro" "$(wslpath -w "$tar_path")" </dev/null
        echo "  ✅  Full distro image: $tar_path"
    fi
    echo "  ℹ️   Restore with: rigz tool wsl -R '$archive'"
}

restore_wsl() {
    local file="$1" name="$2"
    [[ -n "$file" && -f "$file" ]] || { echo "❌ Backup file not found: ${file:-<none>}" >&2; return 1; }
    case "$file" in
        *.tar.gz|*.tgz)
            echo "==> Restoring WSL home from $file..."
            tar -xzf "$file" -C "$HOME"
            [[ -d "$HOME/.ssh" ]] && chmod 700 "$HOME/.ssh" && find "$HOME/.ssh" -type f ! -name '*.pub' ! -name 'known_hosts*' ! -name config -exec chmod 600 {} +
            echo "  ✅  Extracted into $HOME"
            local manifest="$HOME/.wtoolz-backup/repos.tsv" rel origin
            if [[ -f "$manifest" ]]; then
                while IFS=$'\t' read -r rel origin; do
                    [[ -n "$rel" && -n "$origin" ]] || continue
                    if [[ -d "$HOME/$rel/.git" ]]; then
                        echo "  ✅  $rel already present"
                    else
                        echo "  → Cloning $rel from $origin"
                        mkdir -p "$(dirname "$HOME/$rel")"
                        git clone "$origin" "$HOME/$rel" || echo "  ⚠️   Clone failed for $rel" >&2
                    fi
                done < "$manifest"
            fi
            [[ -f "$HOME/.wtoolz-backup/apt-manual.txt" ]] && echo "  ℹ️   Manually installed apt packages are listed in ~/.wtoolz-backup/apt-manual.txt"
            echo "  ℹ️   Next: rigz tool wsl -b, brew bundle --file modules/apps/data/Brewfile.linux, rigz doctor"
            ;;
        *.tar)
            command -v wsl.exe >/dev/null 2>&1 || { echo "❌ wsl.exe not found." >&2; return 1; }
            local wh install_dir
            wh="$(resolve_win_home)" || { echo "❌ Windows user profile not detected." >&2; return 1; }
            install_dir="$wh/AppData/Local/wsl/$name"
            mkdir -p "$install_dir"
            echo "==> Importing $file as WSL distro '$name'..."
            wsl.exe --import "$name" "$(wslpath -w "$install_dir")" "$(wslpath -w "$file")" --version 2 </dev/null
            echo "  ✅  Imported. Launch with: wsl.exe -d $name (set the default user in /etc/wsl.conf [user] if it starts as root)"
            ;;
        *)
            echo "❌ Unsupported backup type (expected .tar.gz from --backup or .tar from --backup --full): $file" >&2
            return 1
            ;;
    esac
}

win_bootstrap() {
    local src="$RIGZ_ROOT/bootstrap/bootstrap.ps1" wh stage win_path
    [[ -f "$src" ]] || { echo "❌ Missing $src" >&2; return 1; }
    wh="$(resolve_win_home)" || { echo "❌ Windows user profile not detected (run inside WSL2)." >&2; return 1; }
    stage="$wh/AppData/Local/Temp/wtoolz-bootstrap.ps1"
    cp "$src" "$stage"
    win_path="$(wslpath -w "$stage")"
    echo "==> Staged Windows bootstrap at $win_path"
    local gsudo_bin=""
    if gsudo_bin="$(find_gsudo_bin 2>/dev/null)" && command -v powershell.exe >/dev/null 2>&1; then
        echo "  🔑 Elevating once with gsudo.exe..."
        "$gsudo_bin" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$win_path" </dev/null
    else
        echo "  ℹ️   gsudo.exe not found. From an elevated Windows PowerShell run:"
        echo "      powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"$win_path\""
    fi
}

mode="check"
backup_dest=""
backup_full=0
restore_file=""
restore_name="${WSL_RESTORE_NAME:-Ubuntu-restored}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            mode="check"
            shift
            ;;
        -a|--apply)
            mode="apply"
            shift
            ;;
        -b|--bootstrap)
            mode="bootstrap"
            shift
            ;;
        -w|--wslconfig)
            mode="wslconfig"
            shift
            ;;
        -B|--backup)
            mode="backup"
            shift
            ;;
        -R|--restore)
            mode="restore"
            restore_file="${2:-}"
            [[ -n "$restore_file" ]] || { echo "❌ --restore requires a backup file" >&2; exit 2; }
            shift 2
            ;;
        -f|--full)
            backup_full=1
            shift
            ;;
        -d|--dest)
            backup_dest="${2:-}"
            [[ -n "$backup_dest" ]] || { echo "❌ --dest requires a directory" >&2; exit 2; }
            shift 2
            ;;
        -D|--distro)
            restore_name="${2:-}"
            [[ -n "$restore_name" ]] || { echo "❌ --distro requires a distro name" >&2; exit 2; }
            shift 2
            ;;
        -W|--win-bootstrap)
            mode="win-bootstrap"
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

case "$mode" in
    check)
        check_wsl_defaults
        ;;
    apply)
        apply_wsl_defaults
        ;;
    bootstrap)
        bootstrap_wsl
        ;;
    wslconfig)
        apply_wslconfig
        ;;
    backup)
        backup_wsl "$(backup_dest_dir "$backup_dest")" "$backup_full"
        ;;
    restore)
        restore_wsl "$restore_file" "$restore_name"
        ;;
    win-bootstrap)
        win_bootstrap
        ;;
esac
