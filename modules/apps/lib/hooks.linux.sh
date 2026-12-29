# shellcheck shell=bash
# modules/apps/lib/hooks.linux.sh — per-app hooks declared in modules/apps/data/apps.linux.json ("hooks": {"install"|"uninstall"|"check": "<id>"}).
# Hook id "foo-bar" maps to function hook_foo_bar_<phase> "<app path>" "<dry_run>".
# "check" hooks print a note (e.g. " [Remote-WSL installed]") to stdout; the others print progress.
# Sourced by modules/apps/lib/backend.sh.

# run_hook <key> <phase> <app path> [dry_run]: no-op when the app declares no hook for the phase.
run_hook() {
    local key="$1" phase="$2" app_path="${3:-}" dry_run="${4:-false}" id fn
    id="$(app_hook "$key" "$phase")"
    [[ -z "$id" ]] && return 0
    fn="hook_${id//-/_}_${phase}"
    if ! declare -F "$fn" >/dev/null; then
        printf "  ❌  %s: hook '%s' has no %s handler\n" "$key" "$id" "$phase" >&2
        return 1
    fi
    "$fn" "$app_path" "$dry_run"
}

hook_vscode_remote_wsl_install() {
    local _app_path="$1" dry_run="${2:-false}"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] code --install-extension ms-vscode-remote.remote-wsl\n"
        return 0
    fi
    if [[ -n "${VSCODE_BIN:-}" && -x "${VSCODE_BIN}" ]]; then
        "$VSCODE_BIN" --install-extension ms-vscode-remote.remote-wsl >/dev/null 2>&1 || true
        printf "  ✅  Ensured VS Code Remote-WSL extension (ms-vscode-remote.remote-wsl)\n"
    elif command -v code &>/dev/null; then
        if [[ -f "$ROOT/modules/tool-vscode/vscode.sh" ]]; then
            bash "$ROOT/modules/tool-vscode/vscode.sh" -s -e remote-wsl >/dev/null 2>&1 || true
        else
            code --install-extension ms-vscode-remote.remote-wsl >/dev/null 2>&1 || true
        fi
        printf "  ✅  Ensured VS Code Remote-WSL extension (ms-vscode-remote.remote-wsl)\n"
    fi
}

hook_vscode_remote_wsl_check() {
    local code_cmd=""
    if [[ -n "${VSCODE_BIN:-}" && -x "${VSCODE_BIN}" ]]; then
        code_cmd="$VSCODE_BIN"
    elif command -v code &>/dev/null; then
        code_cmd="$(command -v code)"
    fi
    if [[ -n "$code_cmd" ]]; then
        local exts host_ok=1 has_host_json=0
        if [[ -z "${VSCODE_BIN:-}" && -d "/mnt/c/Users" ]] && command -v jq &>/dev/null; then
            local ext_json
            for ext_json in /mnt/c/Users/*/.vscode/extensions/extensions.json; do
                if [[ -f "$ext_json" ]]; then
                    has_host_json=1
                    jq -e 'any(.[]; (.identifier.id // "" | ascii_downcase) == "ms-vscode-remote.remote-wsl")' "$ext_json" >/dev/null 2>&1 || host_ok=0
                    break
                fi
            done
        fi
        if [[ "$has_host_json" -eq 1 ]]; then
            if [[ "$host_ok" -eq 1 ]]; then
                printf " [Remote-WSL extension installed]"
            else
                printf " [Remote-WSL extension missing — run: rigz apps install -k vscode]"
            fi
        else
            exts="$("$code_cmd" --list-extensions </dev/null 2>/dev/null | tr -d '\r' | tr '[:upper:]' '[:lower:]' || true)"
            if printf '%s\n' "$exts" | grep -qxF "ms-vscode-remote.remote-wsl"; then
                printf " [Remote-WSL extension installed]"
            else
                printf " [Remote-WSL extension missing — run: rigz apps install -k vscode]"
            fi
        fi
    fi
}


# libicu: .NET apps (SourceGit) load libicu at run time, so ldd never reports it missing, and
# the .deb's dependency on it only takes effect when apt installs the package. Without a system
# libicu, a user-space install bundles the newest libicuNN from the Ubuntu archive into the
# app's usr/lib/x86_64-linux-gnu, which its bin wrapper puts on LD_LIBRARY_PATH.
system_has_libicu() {
    local libs
    libs="$(ldconfig -p 2>/dev/null || true)"
    grep -q 'libicuuc\.so' <<<"$libs"
}

# Prints the user-space app directory of an app path ($USER_APPS_DIR/<key>/bin/<bundle>).
user_app_dir_of() {
    local app_path="$1" dir
    dir="$(dirname -- "$(dirname -- "$app_path")")"
    [[ "$(basename -- "$(dirname -- "$app_path")")" == "bin" && "$(dirname -- "$dir")" == "$USER_APPS_DIR" ]] || return 1
    printf '%s\n' "$dir"
}

has_bundled_libicu() {
    compgen -G "$1/usr/lib/x86_64-linux-gnu/libicuuc.so.*" >/dev/null
}

hook_libicu_install() {
    local app_path="$1" dry_run="${2:-false}" app_dir pkg names tmp_dir
    system_has_libicu && return 0
    if ! app_dir="$(user_app_dir_of "$app_path")"; then
        # A dry run installed nothing, so there is no app path yet: say what a real run does.
        if [[ "$dry_run" == "true" && -z "$app_path" ]]; then
            printf "  [dry-run] bundle libicuNN into the app (no system libicu)\n"
            return 0
        fi
        printf "  ❌  libicu missing and %s is not a user-space install: sudo apt-get install libicu-dev\n" "${app_path:-the app}" >&2
        return 1
    fi
    has_bundled_libicu "$app_dir" && return 0
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] apt-get download libicuNN && dpkg-deb -x libicuNN.deb %s\n" "$app_dir"
        return 0
    fi
    names="$(apt-cache pkgnames libicu 2>/dev/null || true)"
    pkg="$(grep -E '^libicu[0-9]+$' <<<"$names" | sort -V | tail -n 1 || true)"
    if [[ -z "$pkg" ]]; then
        printf "  ❌  No libicuNN package found in the apt archive (run: sudo apt-get update)\n" >&2
        return 1
    fi
    printf "  → Bundling %s into %s (no system libicu)...\n" "$pkg" "$app_dir"
    tmp_dir="$(mktemp -d)"
    local apt_err=""
    apt_err="$(cd "$tmp_dir" && apt-get download "$pkg" 2>&1 >/dev/null)" || true
    local deb
    for deb in "$tmp_dir"/*.deb; do
        [[ -f "$deb" ]] && dpkg-deb -x "$deb" "$app_dir" 2>/dev/null || true
    done
    rm -rf "$tmp_dir"
    if ! has_bundled_libicu "$app_dir"; then
        printf "  ❌  Failed to bundle %s into %s%s\n" "$pkg" "$app_dir" "${apt_err:+: $(tail -n 1 <<<"$apt_err")}" >&2
        return 1
    fi
    printf "  ✅  Bundled %s (%s/usr/lib/x86_64-linux-gnu)\n" "$pkg" "$app_dir"
}

hook_libicu_check() {
    local app_path="$1" app_dir
    system_has_libicu && return 0
    if app_dir="$(user_app_dir_of "$app_path")" && has_bundled_libicu "$app_dir"; then
        printf " [libicu bundled]"
    else
        printf " [libicu missing, the app will not start — run: rigz apps install -k %s]" "$(basename -- "${app_dir:-$app_path}")"
        return 1
    fi
}
