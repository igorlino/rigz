#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-docker/docker.sh
# Checks and enables Docker Desktop's WSL integration for the current distro (WSL2 only).

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path

DISTRO="${WSL_DISTRO_NAME:-Ubuntu}"
HELPER="$RIGZ_LIB/settings_json.py"

show_usage() {
    cat <<'EOF2'
Usage: rigz tool docker [OPTIONS]

Options:
  -c, --check    Verify Docker Desktop settings list this distro and the daemon is reachable (default)
  -a, --apply    Enable Docker Desktop WSL integration for this distro in the settings file
  -r, --restart  With --apply, quit and relaunch Docker Desktop so the change takes effect
  -h, --help     Show this help message

Docker Desktop rewrites its settings on exit, so quit it first (or pass --restart) before --apply.
EOF2
}

docker_running() {
    command -v tasklist.exe >/dev/null 2>&1 || return 1
    # Capture first: piping tasklist into grep -q SIGPIPEs it under pipefail and reads as "not running".
    local procs
    procs="$(tasklist.exe 2>/dev/null </dev/null | tr -d '\r' || true)"
    grep -qi '^Docker Desktop\.exe' <<<"$procs"
}

docker_exe() {
    local c="/mnt/c/Program Files/Docker/Docker/Docker Desktop.exe"
    [[ -x "$c" ]] && { printf '%s\n' "$c"; return 0; }
    return 1
}

check_docker() {
    local rc=0 settings state
    echo "==> Checking Docker Desktop WSL integration ($DISTRO)..."
    if ! settings="$(find_docker_settings)"; then
        echo "  ⚠️   Docker Desktop settings file not found (start Docker Desktop once, accept the EULA, then re-run)"
        rc=1
    else
        state="$(python3 -I "$HELPER" docker-get "$settings" "$DISTRO" 2>&1 || true)"
        if [[ "$state" == "listed" ]]; then
            printf "  ✅  Settings list %s under integrated WSL distros (%s)\n" "$DISTRO" "$settings"
        else
            printf "  ❌  %s is not an integrated WSL distro (run: rigz tool docker -a, or Docker Desktop > Settings > Resources > WSL integration)\n" "$DISTRO"
            rc=1
        fi
    fi
    if ! command -v docker >/dev/null 2>&1; then
        echo "  ❌  docker CLI not found in WSL (enable the integration, then reopen the shell)"
        rc=1
    elif docker info >/dev/null 2>&1; then
        printf "  ✅  docker daemon reachable from WSL (%s)\n" "$(docker context show 2>/dev/null || echo default)"
    else
        echo "  ❌  docker daemon not reachable from WSL (start Docker Desktop and wait for the engine)"
        rc=1
    fi
    return "$rc"
}

apply_docker() {
    local restart="$1" settings result was_running=0
    echo "==> Enabling Docker Desktop WSL integration for $DISTRO..."
    command -v python3 >/dev/null 2>&1 || { echo "  ❌  python3 is required" >&2; return 1; }
    if ! settings="$(find_docker_settings)"; then
        echo "  ❌  Docker Desktop settings file not found; start Docker Desktop once first." >&2
        return 1
    fi
    if docker_running; then
        was_running=1
        if [[ "$restart" -eq 1 ]]; then
            echo "  → Quitting Docker Desktop..."
            taskkill.exe /IM "Docker Desktop.exe" </dev/null >/dev/null 2>&1 || true
            sleep 5
        else
            echo "  ⚠️   Docker Desktop is running and rewrites settings on exit; quit it first or pass --restart." >&2
            return 1
        fi
    fi
    result="$(python3 -I "$HELPER" docker-wsl "$settings" "$DISTRO")"
    case "$result" in
        changed)   echo "  ✅  Added $DISTRO to integrated WSL distros ($settings; backup: settings file + .wtoolz-bak)" ;;
        unchanged) echo "  ✅  $DISTRO is already integrated" ;;
    esac
    if [[ "$restart" -eq 1 && "$was_running" -eq 1 ]]; then
        local exe
        if exe="$(docker_exe)"; then
            echo "  → Relaunching Docker Desktop..."
            ( "$exe" </dev/null >/dev/null 2>&1 & )
        else
            echo "  ⚠️   Docker Desktop.exe not found; start it from the Start menu."
        fi
    elif [[ "$result" == "changed" ]]; then
        echo "  ℹ️   Start (or restart) Docker Desktop for the integration to take effect."
    fi
}

mode="check"
restart=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check) mode="check"; shift ;;
        -a|--apply) mode="apply"; shift ;;
        -r|--restart) restart=1; shift ;;
        -h|--help) show_usage; exit 0 ;;
        *) echo "❌ Unknown argument: $1" >&2; show_usage >&2; exit 2 ;;
    esac
done

if ! is_wsl; then
    echo "ℹ️  Not running inside WSL2; Docker Desktop WSL integration does not apply."
    exit 0
fi

case "$mode" in
    check) check_docker ;;
    apply) apply_docker "$restart" ;;
esac
