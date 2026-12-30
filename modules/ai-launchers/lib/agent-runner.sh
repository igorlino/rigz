#!/usr/bin/env bash
# Shared launcher, sandbox configurator, multi-repo resolver, and dashboard helper
# for Claude Code, OpenAI Codex CLI, Antigravity CLI (agy), and GitHub Copilot CLI.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"

TOOLZ_ROOT="$RIGZ_ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The extension point ai.launch-route (docs/design.md, "Extension points"): one module can
# decide how an agent starts, for example through a gateway. Its file ext/ai.launch-route.sh
# is sourced here and may define any of these functions; each gets the key of the agent
# (agy, claude, codex, copilot) as $1.
#
#   launch_route <agent>
#       Called before the agent starts. It reads and may change three arrays:
#         LAUNCH_CMD   the words that start the agent; it holds the program of the agent
#         LAUNCH_ENV   NAME=value words for the environment of the agent
#         LAUNCH_ARGS  the arguments, with the sandbox settings and the folders already in
#       LAUNCH_DRY_RUN is 1 when the command only prints what it would start: the route then
#       writes no file.
#       It returns 0 when the arrays are as the agent must start, and 1 to leave the agent on
#       its direct route. Any other code stops the launch with that code: the route is
#       required and not ready. It prints the reason and the fix to the error output.
#   launch_route_check <agent>
#       Prints the state of the route as lines of the check ("  ✅  name   detail").
#   launch_route_usage_url <agent>
#       Prints the address of the usage page of the route, or nothing.
#
# Without an owner, or without a function, the agent starts directly.
LAUNCH_ROUTE_LOADED=0
launch_route_load() {
    [[ "$LAUNCH_ROUTE_LOADED" == 0 ]] || return 0
    LAUNCH_ROUTE_LOADED=1
    extension_source ai.launch-route || true
}
launch_route_has() {
    launch_route_load
    declare -F "$1" >/dev/null
}

# Caller must set:
#   AGENT_KEY      ("agy" | "claude" | "codex" | "copilot")
#   AGENT_LABEL    ("Antigravity" | "Claude" | "OpenAI Codex" | "GitHub Copilot")
#   AGENT_BIN      ("agy" | "claude" | "codex" | "copilot")
#   DEFAULT_URL    (default usage dashboard URL)
#   USAGE_URL      (resolved usage URL after env override)

show_agent_usage() {
    cat <<EOF
Usage: rigz ai ${AGENT_KEY} [OPTIONS] [URL] [-- <agent-args...>]
       s-${AGENT_KEY} [-d <path[:ro]>] [-P <profile>] [-n] [<agent-args...>]
       sbx-${AGENT_KEY} [-d <path[:ro]>] [-n] [<agent-args...>]
       dc-${AGENT_KEY} [--rebuild] [-n] [<agent-args...>]

Manage ${AGENT_LABEL} usage dashboard, persistent sandbox policy, and multi-repo CLI sessions.
When in run mode (-r, s-${AGENT_KEY}, sbx-${AGENT_KEY}, dc-${AGENT_KEY}), unknown flags are auto-forwarded to ${AGENT_BIN}.

Options:
  -u, --usage              Open the ${AGENT_LABEL} usage dashboard in Google Chrome (default action)
  -p, --print              Print the usage dashboard URL without opening
  -c, --check              Check ${AGENT_BIN} binary, configured sandbox mode, and sbx status
  -S, --configure <mode>   Persist default host sandbox policy (none|seatbelt|docker)
  -r, --run                Launch ${AGENT_BIN} in the current working directory
  -s, --sandbox <mode>     Launch with on-demand sandbox mode (none|seatbelt|docker|sbx), or inside
                           the dev container of the project (devcontainer)
      --rebuild            With -s devcontainer: remove the container and build it again
  -P, --profile <profile>  Codex sandbox profile (read-only|workspace-write|danger-full-access); Codex only
  -l, --login              Sign in to Codex (skips when already signed in); Codex only
  -m, --method <method>    Login method for -l: device (default), browser, or key (1Password); Codex only
  -L, --logout             Sign out of Codex and clear stored credentials; Codex only
  -d, --dir <path[:ro]>    Include additional repository/directory in session (repeatable)
  -n, --dry-run            Print resolved environment and command without executing
  -h, --help               Show this help message
EOF
}

resolve_abs_dir() {
    local raw="$1"
    local mode="rw"
    local path_part="$raw"
    if [[ "$raw" == *:ro ]]; then
        mode="ro"
        path_part="${raw%:ro}"
    elif [[ "$raw" == *:rw ]]; then
        mode="rw"
        path_part="${raw%:rw}"
    fi

    if [[ ! -e "$path_part" ]]; then
        echo "❌ Directory or path does not exist: $path_part" >&2
        return 1
    fi

    local abs_path
    if [[ -d "$path_part" ]]; then
        abs_path="$(cd "$path_part" && pwd -P)"
    else
        abs_path="$(cd "$(dirname "$path_part")" && pwd -P)/$(basename "$path_part")"
    fi
    printf '%s\t%s\n' "$abs_path" "$mode"
}

# Resolve any path (existing or not-yet-created file) to its canonical XNU vnode path
# so macOS sandbox-exec (Seatbelt) subpath/literal filters match even across /var -> /private/var
# or /tmp -> /private/tmp symlinks.
canonicalize_seatbelt_path() {
    local target="$1"
    [[ -z "$target" ]] && return 0
    if [[ -d "$target" ]]; then
        (cd -- "$target" && pwd -P)
    elif [[ -d "$(dirname -- "$target")" ]]; then
        printf '%s/%s\n' "$(cd -- "$(dirname -- "$target")" && pwd -P)" "$(basename -- "$target")"
    else
        printf '%s\n' "$target"
    fi
}

# Build a macOS Seatbelt (.sb) profile string that denies file writes by default,
# allows writes only to canonicalized $PWD, :rw extra dirs, agent state dirs, and /private/tmp,
# and explicitly denies writes to shell profiles, credentials, and any :ro extra dirs.
build_seatbelt_profile() {
    local workdir
    workdir="$(canonicalize_seatbelt_path "$1")"
    shift
    local real_home
    real_home="$(canonicalize_seatbelt_path "$HOME")"

    local rw_dirs=(
        "$workdir"
        "$real_home/.claude"
        "$real_home/.codex"
        "$real_home/.gemini"
        "$real_home/.agy"
        "$real_home/.antigravity"
        "$real_home/.cache"
        "$real_home/.npm"
        "/dev"
        "/private/tmp"
        "/private/var/tmp"
        "/private/var/folders"
    )
    local ro_dirs=()

    local spec
    for spec in "$@"; do
        [[ -z "$spec" ]] && continue
        if [[ "$spec" == *:ro ]]; then
            ro_dirs+=("$(canonicalize_seatbelt_path "${spec%:ro}")")
        else
            rw_dirs+=("$(canonicalize_seatbelt_path "${spec%:rw}")")
        fi
    done

    printf '(version 1)\n'
    printf '(allow default)\n'
    printf '(deny file-write*)\n'

    local d
    for d in "${rw_dirs[@]}"; do
        [[ -n "$d" ]] && printf '(allow file-write* (subpath "%s"))\n' "$d"
    done

    local protected=(
        "$real_home/.zshrc"
        "$real_home/.bashrc"
        "$real_home/.profile"
        "$real_home/.zprofile"
        "$real_home/.gitconfig"
        "$real_home/.netrc"
        "$real_home/.npmrc"
        "$real_home/.ssh"
        "$real_home/.gnupg"
        "$real_home/.aws"
    )
    for d in "${protected[@]}"; do
        printf '(deny file-write* (literal "%s") (subpath "%s"))\n' "$d" "$d"
    done

    if [[ ${#ro_dirs[@]} -gt 0 ]]; then
        for d in "${ro_dirs[@]}"; do
            [[ -n "$d" ]] && printf '(deny file-write* (subpath "%s"))\n' "$d"
        done
    fi
}

# Build Linux Bubblewrap (bwrap) arguments that mount the root filesystem read-only,
# bind writable only canonicalized $PWD, :rw extra dirs, agent state dirs, and /tmp,
# and re-bind protected dotfiles and :ro extra dirs read-only on top.
build_bwrap_args() {
    local workdir
    workdir="$(canonicalize_seatbelt_path "$1")"
    shift
    local real_home
    real_home="$(canonicalize_seatbelt_path "$HOME")"

    local args=(
        --ro-bind / /
        --dev /dev
        --proc /proc
        --bind /tmp /tmp
    )

    local rw_dirs=(
        "$workdir"
        "$real_home/.claude"
        "$real_home/.codex"
        "$real_home/.gemini"
        "$real_home/.agy"
        "$real_home/.antigravity"
        "$real_home/.cache"
        "$real_home/.npm"
    )
    local ro_dirs=()

    local spec
    for spec in "$@"; do
        [[ -z "$spec" ]] && continue
        if [[ "$spec" == *:ro ]]; then
            ro_dirs+=("$(canonicalize_seatbelt_path "${spec%:ro}")")
        else
            rw_dirs+=("$(canonicalize_seatbelt_path "${spec%:rw}")")
        fi
    done

    local d
    for d in "${rw_dirs[@]}"; do
        [[ -n "$d" && -e "$d" ]] && args+=(--bind "$d" "$d")
    done

    local protected=(
        "$real_home/.zshrc"
        "$real_home/.bashrc"
        "$real_home/.profile"
        "$real_home/.zprofile"
        "$real_home/.gitconfig"
        "$real_home/.netrc"
        "$real_home/.npmrc"
        "$real_home/.ssh"
        "$real_home/.gnupg"
        "$real_home/.aws"
    )
    for d in "${protected[@]}"; do
        [[ -e "$d" ]] && args+=(--ro-bind "$d" "$d")
    done

    if [[ ${#ro_dirs[@]} -gt 0 ]]; then
        for d in "${ro_dirs[@]}"; do
            [[ -n "$d" && -e "$d" ]] && args+=(--ro-bind "$d" "$d")
        done
    fi

    printf '%s\n' "${args[@]}"
}

# Codex auth helpers (codex login status / login / logout).
# `codex login status` exit codes are undocumented, so the output text decides, not rc alone.
codex_auth_status() {
    local out rc=0
    out="$(codex login status 2>&1)" || rc=$?
    CODEX_AUTH_DETAIL="$(printf '%s' "$out" | head -n1)"
    [[ "$rc" -eq 0 && "$out" == *[Ll]ogged\ in* ]]
}

codex_auth_file_mode() {
    local f="${CODEX_HOME:-$HOME/.codex}/auth.json"
    [[ -f "$f" ]] || return 1
    # On macOS Codex may keep its credentials in the Keychain, so a missing auth.json is fine there.
    file_perm_octal "$f" 2>/dev/null
}

codex_login() {
    local method="${1:-device}"
    if ! command -v codex &>/dev/null; then
        echo "❌ 'codex' CLI is not installed in PATH (run: rigz setup)." >&2
        return 1
    fi
    if codex_auth_status; then
        echo "✅ Already signed in: ${CODEX_AUTH_DETAIL} (run: rigz ai codex -L to sign out first)"
        return 0
    fi
    case "$method" in
        device)
            echo "==> Device-code sign-in (works on WSL2/headless; open the printed link in any browser)"
            echo "    If OpenAI asks to verify the login, pick 'Try with email' and enter the emailed code."
            echo "    The app prompt fails with 'device is not trusted' on a new machine: https://help.openai.com/en/articles/9889414"
            codex login --device-auth || {
                echo "❌ Device login failed. If the page rejects the code, enable device code login:" >&2
                echo "   ChatGPT Settings > Security (personal) or Workspace permissions (admin)." >&2
                return 1
            }
            ;;
        browser)
            echo "==> Browser sign-in (callback on localhost:1455; on WSL2/SSH prefer: rigz ai codex -l -m device)"
            codex login
            ;;
        key)
            local ref="${CODEX_KEY_REF:-op://Private/OpenAI API/credential}"
            # shellcheck source=lib/op-helpers.sh
            source "$RIGZ_LIB/op-helpers.sh"
            echo "==> API key sign-in from 1Password ($ref)"
            op_read_with_retry "$ref" | codex login --with-api-key
            ;;
        *)
            echo "❌ Unknown login method '$method' (expected: device, browser, key)" >&2
            return 1
            ;;
    esac
    if codex_auth_status; then
        echo "✅ ${CODEX_AUTH_DETAIL}"
    else
        echo "❌ Login did not complete; 'codex login status' reports: ${CODEX_AUTH_DETAIL:-not signed in}" >&2
        return 1
    fi
}

codex_logout() {
    command -v codex &>/dev/null || { echo "❌ 'codex' CLI is not installed in PATH." >&2; return 1; }
    codex logout
}

check_agent_status() {
    echo "==> Checking ${AGENT_LABEL} (${AGENT_BIN}) status & sandbox configuration..."
    if command -v "$AGENT_BIN" &>/dev/null; then
        local bin_path
        bin_path="$(command -v "$AGENT_BIN")"
        if [[ "$AGENT_KEY" == "claude" ]] && is_claude_postinstall_stub "$bin_path"; then
            if ensure_claude_native_binary; then
                printf "  ✅  %-18s %s (repaired postinstall native binary)\n" "${AGENT_BIN} binary" "$bin_path"
            else
                printf "  ❌  %-18s %s (postinstall stub; run: rigz doctor -f)\n" "${AGENT_BIN} binary" "$bin_path"
            fi
        else
            printf "  ✅  %-18s %s\n" "${AGENT_BIN} binary" "$bin_path"
        fi
    else
        printf "  ⚠️  %-18s not found in PATH\n" "${AGENT_BIN} binary"
    fi

    case "$AGENT_KEY" in
        agy|antigravity)
            # Antigravity CLI reads ~/.gemini/antigravity-cli/settings.json (the Homebrew cask zaps this dir).
            local cfg="$HOME/.gemini/antigravity-cli/settings.json"
            if [[ -f "$cfg" ]]; then
                local sb_val
                sb_val="$(jq -r 'if .enableTerminalSandbox == true then "true" elif .enableTerminalSandbox == false then "false" else "unset" end' "$cfg" 2>/dev/null || echo "unset")"
                printf "  ✅  %-18s %s (enableTerminalSandbox=%s)\n" "settings.json" "$cfg" "$sb_val"
            else
                printf "  ℹ️  %-18s %s (not created yet; default: unsandboxed unless -s passed)\n" "settings.json" "$cfg"
            fi
            if [[ -f "$HOME/.agy/settings.json" ]]; then
                # shellcheck disable=SC2088
                printf "  ⚠️  %-18s %s (legacy file, ignored by agy; run: rigz doctor -f)\n" "legacy settings" "~/.agy/settings.json"
            fi
            ;;
        copilot)
            local cfg="${COPILOT_HOME:-$HOME/.copilot}/settings.json"
            if [[ -f "$cfg" ]]; then
                local sb_val
                sb_val="$(jq -r 'if .sandbox.enabled == true then "true" elif .sandbox.enabled == false then "false" else "unset" end' "$cfg" 2>/dev/null || echo "unset")"
                printf "  ✅  %-18s %s (sandbox.enabled=%s)\n" "settings.json" "$cfg" "$sb_val"
            else
                printf "  ℹ️  %-18s %s (not created yet; default: unsandboxed unless -s passed)\n" "settings.json" "$cfg"
            fi
            ;;
        claude)
            local cfg="$HOME/.claude/settings.json"
            if [[ -f "$cfg" ]]; then
                local sb_val
                sb_val="$(jq -r 'if .sandbox.enabled == true then "true" elif .sandbox.enabled == false then "false" else "unset" end' "$cfg" 2>/dev/null || echo "unset")"
                printf "  ✅  %-18s %s (sandbox.enabled=%s)\n" "settings.json" "$cfg" "$sb_val"
            else
                printf "  ℹ️  %-18s %s (not created yet)\n" "settings.json" "$cfg"
            fi
            ;;
        codex)
            local cfg="$HOME/.codex/config.toml"
            if [[ -f "$cfg" ]]; then
                local sb_val
                sb_val="$(awk -F'=' '/^[[:space:]]*sandbox_mode[[:space:]]*=/{gsub(/[ "\047]/, "", $2); print $2; exit}' "$cfg" 2>/dev/null || true)"
                printf "  ✅  %-18s %s (sandbox_mode=%s)\n" "config.toml" "$cfg" "${sb_val:-unset}"
            else
                printf "  ℹ️  %-18s %s (not created yet)\n" "config.toml" "$cfg"
            fi
            if command -v codex &>/dev/null; then
                if codex_auth_status; then
                    printf "  ✅  %-18s %s\n" "auth" "$CODEX_AUTH_DETAIL"
                else
                    printf "  ⚠️  %-18s not signed in (run: rigz ai codex -l)\n" "auth"
                fi
                local amode
                if amode="$(codex_auth_file_mode)" && [[ "$amode" != "600" ]]; then
                    printf "  ⚠️  %-18s auth.json mode %s (run: chmod 600 %s/auth.json)\n" "auth.json" "$amode" "${CODEX_HOME:-$HOME/.codex}"
                fi
                local store
                store="$(awk -F'=' '/^[[:space:]]*(cli_auth_credentials_store|forced_login_method)[[:space:]]*=/{gsub(/[ "\047]/, "", $2); gsub(/[ ]/, "", $1); printf "%s=%s ", $1, $2}' "$cfg" 2>/dev/null || true)"
                [[ -n "$store" ]] && printf "  ℹ️  %-18s %s\n" "auth config" "$store"
            fi
            ;;
    esac

    if launch_route_has launch_route_check; then
        launch_route_check "$AGENT_KEY"
    fi

    if [[ "${RIGZ_DOCTOR_SKIP_SBX:-0}" != "1" ]]; then
        if command -v sbx &>/dev/null; then
            printf "  ✅  %-18s %s\n" "docker sbx" "$(command -v sbx)"
        else
            printf "  ℹ️  %-18s not installed (install via: %s)\n" "docker sbx" "$(sbx_install_hint)"
        fi
    fi
}

configure_agent_sandbox() {
    local mode="$1"
    [[ "$mode" == "bwrap" ]] && mode="seatbelt"
    case "$mode" in
        none|seatbelt|docker) ;;
        *)
            echo "❌ Invalid sandbox configuration mode '$mode' (expected: none, seatbelt, bwrap, or docker)" >&2
            exit 1
            ;;
    esac

    case "$AGENT_KEY" in
        agy|antigravity)
            if [[ "$mode" == "docker" ]]; then
                echo "ℹ️  Antigravity has no Docker sandbox. For microVM isolation, use 'rigz sbx run -a agy' or 'rigz ai agy -s sbx'."
                return 0
            fi
            local cfg_dir="$HOME/.gemini/antigravity-cli"
            local cfg="$cfg_dir/settings.json"
            mkdir -p "$cfg_dir"
            [[ -f "$cfg" ]] || echo '{}' > "$cfg"
            local json_val='false'
            [[ "$mode" == "seatbelt" ]] && json_val='true'
            local tmp
            tmp="$(mktemp)"
            jq --argjson v "$json_val" '.enableTerminalSandbox = $v' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
            chmod 600 "$cfg" 2>/dev/null || true
            printf "  ✅  Configured %s: .enableTerminalSandbox = %s\n" "$cfg" "$json_val"
            ;;
        copilot)
            if [[ "$mode" == "docker" ]]; then
                echo "ℹ️  Copilot CLI has no Docker sandbox. For microVM isolation, use 'rigz sbx run -a copilot' or 'rigz ai copilot -s sbx'."
                return 0
            fi
            # Copilot CLI's own command sandbox (MXC, Seatbelt backend on macOS): sandbox.enabled in ~/.copilot/settings.json
            local cfg_dir="${COPILOT_HOME:-$HOME/.copilot}"
            local cfg="$cfg_dir/settings.json"
            mkdir -p "$cfg_dir"
            [[ -f "$cfg" ]] || echo '{}' > "$cfg"
            local json_val='false'
            [[ "$mode" == "seatbelt" ]] && json_val='true'
            local tmp
            tmp="$(mktemp)"
            jq --argjson v "$json_val" '.sandbox = (.sandbox // {}) | .sandbox.enabled = $v' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
            chmod 600 "$cfg" 2>/dev/null || true
            printf "  ✅  Configured %s: .sandbox.enabled = %s\n" "$cfg" "$json_val"
            ;;
        claude)
            if [[ "$mode" == "docker" ]]; then
                echo "ℹ️  For container/microVM isolation with Claude Code, use 'rigz sbx run -a claude' or 'rigz ai claude -s sbx'."
                return 0
            fi
            local cfg_dir="$HOME/.claude"
            local cfg="$cfg_dir/settings.json"
            mkdir -p "$cfg_dir"
            [[ -f "$cfg" ]] || echo '{}' > "$cfg"
            local tmp
            tmp="$(mktemp)"
            if [[ "$mode" == "seatbelt" ]]; then
                jq '.sandbox = (.sandbox // {}) | .sandbox.enabled = true | .sandbox.filesystem = (.sandbox.filesystem // {}) | .sandbox.filesystem.denyWrite = ((.sandbox.filesystem.denyWrite // []) + ["~/.zshrc", "~/.bashrc", "~/.profile", "~/.gitconfig", "~/.ssh"] | unique)' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
                printf "  ✅  Configured %s: .sandbox.enabled = true (with dotfile denyWrite protection)\n" "$cfg"
            else
                jq '.sandbox = (.sandbox // {}) | .sandbox.enabled = false' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
                printf "  ✅  Configured %s: .sandbox.enabled = false\n" "$cfg"
            fi
            chmod 600 "$cfg" 2>/dev/null || true
            ;;
        codex)
            if [[ "$mode" == "docker" ]]; then
                echo "ℹ️  For container/microVM isolation with Codex, use 'rigz sbx run -a codex' or 'rigz ai codex -s sbx'."
                return 0
            fi
            local cfg_dir="$HOME/.codex"
            local cfg="$cfg_dir/config.toml"
            mkdir -p "$cfg_dir"
            local toml_val="workspace-write"
            [[ "$mode" == "none" ]] && toml_val="danger-full-access"
            if [[ -f "$cfg" ]] && grep -qE '^[[:space:]]*sandbox_mode[[:space:]]*=' "$cfg"; then
                local tmp
                tmp="$(mktemp)"
                awk -v val="$toml_val" '
                    /^[[:space:]]*sandbox_mode[[:space:]]*=/ {
                        print "sandbox_mode = \"" val "\""
                        next
                    }
                    { print }
                ' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
            else
                printf 'sandbox_mode = "%s"\n' "$toml_val" >> "$cfg"
            fi
            chmod 600 "$cfg" 2>/dev/null || true
            printf "  ✅  Configured %s: sandbox_mode = \"%s\"\n" "$cfg" "$toml_val"
            ;;
    esac
}

run_agent_session() {
    local sandbox_mode="$1"
    [[ "$sandbox_mode" == "bwrap" ]] && sandbox_mode="seatbelt"
    local seatbelt_profile="$2"
    local dry_run="$3"
    shift 3

    # Remaining args are parsed from arrays set in caller:
    #   EXTRA_DIRS_RAW, AGENT_PASSTHROUGH_ARGS

    # The dev container of the project: the agent starts inside it (lib/devcontainer-tier.sh).
    if [[ "$sandbox_mode" == "devcontainer" ]]; then
        # shellcheck source=modules/ai-launchers/lib/devcontainer-tier.sh
        source "$SCRIPT_DIR/lib/devcontainer-tier.sh"
        run_agent_devcontainer "$seatbelt_profile" "$dry_run" "${DC_REBUILD:-0}"
        return 0
    fi
    if [[ "${DC_REBUILD:-0}" -eq 1 ]]; then
        echo "❌ --rebuild is for -s devcontainer only." >&2
        exit 2
    fi
    local resolved_dirs=()
    local resolved_modes=()
    local entry d_path d_mode
    if [[ ${#EXTRA_DIRS_RAW[@]} -gt 0 ]]; then
        for raw_d in "${EXTRA_DIRS_RAW[@]}"; do
            entry="$(resolve_abs_dir "$raw_d")"
            d_path="${entry%%$'\t'*}"
            d_mode="${entry##*$'\t'}"
            resolved_dirs+=("$d_path")
            resolved_modes+=("$d_mode")
        done
    fi

    # Delegate to Docker Sandboxes (sbx) when requested; no agent has its own Docker sandbox mode
    if [[ "$sandbox_mode" == "sbx" || "$sandbox_mode" == "docker" ]]; then
        local sbx_args=(-a "$AGENT_KEY")
        [[ "$dry_run" -eq 1 ]] && sbx_args+=(-n)
        local i
        for (( i=0; i<${#resolved_dirs[@]}; i++ )); do
            if [[ "${resolved_modes[$i]}" == "ro" ]]; then
                sbx_args+=(-d "${resolved_dirs[$i]}:ro")
            else
                sbx_args+=(-d "${resolved_dirs[$i]}")
            fi
        done
        if [[ ${#AGENT_PASSTHROUGH_ARGS[@]} -gt 0 ]]; then
            sbx_args+=(-- "${AGENT_PASSTHROUGH_ARGS[@]}")
        fi
        exec bash "$TOOLZ_ROOT/modules/sbx/run.sh" "${sbx_args[@]}"
    fi

    local env_exports=()
    local cmd_args=()
    local i

    case "$AGENT_KEY" in
        agy|antigravity)
            # Antigravity CLI: native terminal sandbox (--sandbox / enableTerminalSandbox) and --add-dir.
            # It has no Seatbelt profiles, no Docker mode, and no read-only workspace dirs.
            if [[ -n "$seatbelt_profile" ]]; then
                echo "❌ -P/--profile is not supported for Antigravity (agy has one built-in terminal sandbox: -s seatbelt)" >&2
                exit 1
            fi
            case "$sandbox_mode" in
                none)
                    cmd_args+=(--settings '{"enableTerminalSandbox":false}')
                    ;;
                seatbelt)
                    cmd_args+=(--sandbox)
                    ;;
                "")
                    ;;
                *)
                    echo "❌ Unsupported sandbox mode '$sandbox_mode' for Antigravity (expected: none, seatbelt, docker, sbx, devcontainer)" >&2
                    exit 1
                    ;;
            esac

            for (( i=0; i<${#resolved_dirs[@]}; i++ )); do
                if [[ "${resolved_modes[$i]}" == "ro" ]]; then
                    echo "⚠️  agy cannot mount '${resolved_dirs[$i]}' read-only; it is added writable. Use '-s sbx' to enforce :ro." >&2
                fi
                cmd_args+=(--add-dir "${resolved_dirs[$i]}")
            done
            ;;

        copilot)
            # Copilot CLI: native command sandbox (--sandbox / --no-sandbox) and --add-dir.
            # Its read-only path policy is only editable via /sandbox, so :ro cannot be passed per session.
            if [[ -n "$seatbelt_profile" ]]; then
                echo "❌ -P/--profile is not supported for Copilot (copilot has one built-in command sandbox: -s seatbelt)" >&2
                exit 1
            fi
            case "$sandbox_mode" in
                none)
                    cmd_args+=(--no-sandbox)
                    ;;
                seatbelt)
                    cmd_args+=(--sandbox)
                    ;;
                "")
                    ;;
                *)
                    echo "❌ Unsupported sandbox mode '$sandbox_mode' for Copilot (expected: none, seatbelt, docker, sbx, devcontainer)" >&2
                    exit 1
                    ;;
            esac

            for (( i=0; i<${#resolved_dirs[@]}; i++ )); do
                if [[ "${resolved_modes[$i]}" == "ro" ]]; then
                    echo "⚠️  copilot cannot mount '${resolved_dirs[$i]}' read-only per session; it is added writable. Use '-s sbx' to enforce :ro." >&2
                fi
                cmd_args+=(--add-dir "${resolved_dirs[$i]}")
            done
            ;;

        claude)
            case "$sandbox_mode" in
                none)
                    cmd_args+=(--settings '{"sandbox":{"enabled":false}}')
                    ;;
                seatbelt)
                    local allow_write_json deny_write_json deny_edit_json real_pwd
                    real_pwd="$(canonicalize_seatbelt_path "$PWD")"
                    allow_write_json="$(printf '%s\n' "$real_pwd" | jq -R . | jq -s .)"
                    deny_write_json='["~/.zshrc","~/.bashrc","~/.profile","~/.gitconfig","~/.ssh"]'
                    deny_edit_json='[]'
                    for (( i=0; i<${#resolved_dirs[@]}; i++ )); do
                        if [[ "${resolved_modes[$i]}" == "rw" ]]; then
                            allow_write_json="$(jq --arg p "${resolved_dirs[$i]}" '. + [$p]' <<<"$allow_write_json")"
                        elif [[ "${resolved_modes[$i]}" == "ro" ]]; then
                            deny_write_json="$(jq --arg p "${resolved_dirs[$i]}" '. + [$p]' <<<"$deny_write_json")"
                            # Seatbelt denyWrite only confines Bash; Edit/Write tools need a permission deny rule.
                            deny_edit_json="$(jq --arg p "Edit(/${resolved_dirs[$i]}/**)" '. + [$p]' <<<"$deny_edit_json")"
                        fi
                    done
                    local settings_json
                    settings_json="$(jq -cn --argjson aw "$allow_write_json" --argjson dw "$deny_write_json" --argjson de "$deny_edit_json" '{sandbox:{enabled:true,filesystem:{allowWrite:$aw,denyWrite:$dw}}} + (if ($de | length) > 0 then {permissions:{deny:$de}} else {} end)')"
                    cmd_args+=(--settings "$settings_json")
                    ;;
                "")
                    ;;
                *)
                    echo "❌ Unsupported sandbox mode '$sandbox_mode' for Claude (expected: none, seatbelt, docker, sbx, devcontainer)" >&2
                    exit 1
                    ;;
            esac

            for (( i=0; i<${#resolved_dirs[@]}; i++ )); do
                cmd_args+=(--add-dir "${resolved_dirs[$i]}")
            done
            ;;

        codex)
            local codex_profile=""
            case "$sandbox_mode" in
                none)
                    codex_profile="${seatbelt_profile:-danger-full-access}"
                    ;;
                seatbelt)
                    codex_profile="${seatbelt_profile:-workspace-write}"
                    ;;
                "")
                    codex_profile="$seatbelt_profile"
                    ;;
                *)
                    echo "❌ Unsupported sandbox mode '$sandbox_mode' for Codex (expected: none, seatbelt, docker, sbx, devcontainer)" >&2
                    exit 1
                    ;;
            esac
            if [[ -n "$codex_profile" ]]; then
                cmd_args+=(-s "$codex_profile")
            fi

            # Codex --add-dir grants write access, so :ro dirs are left out: its Seatbelt
            # profiles (workspace-write, read-only) already allow reads everywhere.
            for (( i=0; i<${#resolved_dirs[@]}; i++ )); do
                if [[ "${resolved_modes[$i]}" == "ro" ]]; then
                    if [[ "$codex_profile" != "workspace-write" && "$codex_profile" != "read-only" ]]; then
                        echo "⚠️  codex enforces '${resolved_dirs[$i]}' read-only only under -P workspace-write or read-only. Use '-s sbx' to enforce :ro." >&2
                    fi
                    continue
                fi
                cmd_args+=(--add-dir "${resolved_dirs[$i]}")
            done
            ;;
    esac

    if [[ ${#AGENT_PASSTHROUGH_ARGS[@]} -gt 0 ]]; then
        cmd_args+=("${AGENT_PASSTHROUGH_ARGS[@]}")
    fi

    # The owner of the launch route may change how the agent starts.
    LAUNCH_CMD=("$AGENT_BIN")
    LAUNCH_ENV=(${env_exports[@]+"${env_exports[@]}"})
    LAUNCH_ARGS=(${cmd_args[@]+"${cmd_args[@]}"})
    if launch_route_has launch_route; then
        local route_rc=0
        # shellcheck disable=SC2034  # read by the route
        LAUNCH_DRY_RUN="$dry_run"
        launch_route "$AGENT_KEY" || route_rc=$?
        case "$route_rc" in
            0) ;;
            1)
                LAUNCH_CMD=("$AGENT_BIN")
                LAUNCH_ENV=(${env_exports[@]+"${env_exports[@]}"})
                LAUNCH_ARGS=(${cmd_args[@]+"${cmd_args[@]}"})
                ;;
            *) exit "$route_rc" ;;
        esac
        if [[ ${#LAUNCH_CMD[@]} -eq 0 ]]; then
            echo "❌ The launch route of ${AGENT_LABEL} gave no program to start." >&2
            exit 1
        fi
    fi
    env_exports=(${LAUNCH_ENV[@]+"${LAUNCH_ENV[@]}"})
    cmd_args=(${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"})

    if [[ "$dry_run" -eq 1 ]]; then
        if [[ ${#env_exports[@]} -gt 0 ]]; then
            printf '%s ' "${env_exports[@]}"
        fi
        printf '%s' "${LAUNCH_CMD[0]}"
        if [[ ${#LAUNCH_CMD[@]} -gt 1 ]]; then
            printf ' %q' "${LAUNCH_CMD[@]:1}"
        fi
        if [[ ${#cmd_args[@]} -gt 0 ]]; then
            printf ' %q' "${cmd_args[@]}"
        fi
        printf '\n'
        return 0
    fi

    if ! command -v "${LAUNCH_CMD[0]}" &>/dev/null; then
        echo "❌ '${LAUNCH_CMD[0]}' CLI is not installed in PATH." >&2
        exit 1
    fi

    if [[ "$AGENT_KEY" == "claude" ]]; then
        ensure_claude_native_binary || true
    fi

    if [[ "$AGENT_KEY" == "codex" ]] && ! codex_auth_status; then
        echo "⚠️  Codex is not signed in. Sign in first: rigz ai codex -l (device code; works on WSL2)" >&2
    fi

    if [[ ${#env_exports[@]} -gt 0 ]]; then
        exec env "${env_exports[@]}" "${LAUNCH_CMD[@]}" ${cmd_args[@]+"${cmd_args[@]}"}
    else
        exec "${LAUNCH_CMD[@]}" ${cmd_args[@]+"${cmd_args[@]}"}
    fi
}

dispatch_agent_cli() {
    local action="usage"
    local sandbox_mode=""
    local configure_mode=""
    local seatbelt_profile=""
    local dry_run=0
    local login_method="device"
    local url="$USAGE_URL"
    EXTRA_DIRS_RAW=()
    AGENT_PASSTHROUGH_ARGS=()
    DC_REBUILD=0

    while [[ $# -gt 0 ]]; do
        # Codex-only auth flags; in run mode -m/-l/-L stay codex passthrough flags (-m is --model).
        if [[ "$AGENT_KEY" == "codex" && "$action" != "run" ]]; then
            case "$1" in
                -l|--login) action="login"; shift; continue ;;
                -L|--logout) action="logout"; shift; continue ;;
                -m|--method)
                    login_method="${2:-}"
                    if [[ -z "$login_method" ]]; then
                        echo "❌ --method requires a value (device|browser|key)" >&2
                        exit 2
                    fi
                    shift 2; continue ;;
            esac
        fi
        case "$1" in
            -u|--usage)
                if [[ "$action" == "run" ]]; then
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                else
                    action="usage"
                fi
                shift
                ;;
            -p|--print)
                if [[ "$action" == "run" ]]; then
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                else
                    action="print"
                fi
                shift
                ;;
            -c|--check)
                if [[ "$action" == "run" ]]; then
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                else
                    action="check"
                fi
                shift
                ;;
            -S|--configure)
                if [[ "$action" == "run" ]]; then
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                    shift
                else
                    action="configure"
                    configure_mode="${2:-}"
                    if [[ -z "$configure_mode" ]]; then
                        echo "❌ --configure requires a mode (none|seatbelt|docker)" >&2
                        exit 2
                    fi
                    shift 2
                fi
                ;;
            -r|--run)
                action="run"
                shift
                ;;
            -s|--sandbox)
                action="run"
                sandbox_mode="${2:-}"
                if [[ -z "$sandbox_mode" ]]; then
                    echo "❌ --sandbox requires a mode (none|seatbelt|docker|sbx|devcontainer)" >&2
                    exit 2
                fi
                shift 2
                ;;
            --rebuild)
                action="run"
                DC_REBUILD=1
                shift
                ;;
            -P|--profile)
                action="run"
                seatbelt_profile="${2:-}"
                if [[ -z "$seatbelt_profile" ]]; then
                    echo "❌ --profile requires a Seatbelt profile name" >&2
                    exit 2
                fi
                shift 2
                ;;
            -d|--dir)
                action="run"
                if [[ -z "${2:-}" ]]; then
                    echo "❌ --dir requires a directory path" >&2
                    exit 2
                fi
                EXTRA_DIRS_RAW+=("$2")
                shift 2
                ;;
            -n|--dry-run)
                dry_run=1
                shift
                ;;
            -h|--help)
                show_agent_usage
                exit 0
                ;;
            --)
                action="run"
                shift
                while [[ $# -gt 0 ]]; do
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                    shift
                done
                ;;
            http://*|https://*)
                if [[ "$action" == "run" ]]; then
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                else
                    url="$1"
                    action="usage"
                fi
                shift
                ;;
            *)
                if [[ "$action" == "run" ]]; then
                    AGENT_PASSTHROUGH_ARGS+=("$1")
                    shift
                else
                    echo "Unknown argument: $1" >&2
                    show_agent_usage >&2
                    exit 2
                fi
                ;;
        esac
    done

    if [[ -n "$configure_mode" ]]; then
        configure_agent_sandbox "$configure_mode"
        if [[ "$action" == "configure" ]]; then
            return 0
        fi
    fi

    # The usage page of the launch route, unless the caller named one.
    if [[ "$url" == "${DEFAULT_URL:-}" && ( "$action" == print || "$action" == usage ) ]] && launch_route_has launch_route_usage_url; then
        local route_url
        route_url="$(launch_route_usage_url "$AGENT_KEY")" || route_url=""
        [[ -n "$route_url" ]] && url="$route_url"
    fi
    case "$action" in
        print)
            echo "$url"
            ;;
        check)
            check_agent_status
            ;;
        login)
            codex_login "$login_method"
            ;;
        logout)
            codex_logout
            ;;
        run)
            run_agent_session "$sandbox_mode" "$seatbelt_profile" "$dry_run"
            ;;
        usage)
            if [[ "$dry_run" -eq 1 ]]; then
                echo "open -a \"Google Chrome\" \"$url\""
                exit 0
            fi
            echo "Opening ${AGENT_LABEL} usage dashboard in Google Chrome..."
            echo "→ $url"
            if platform_is_macos; then
                if command -v open &>/dev/null; then
                    open -a "Google Chrome" "$url" 2>/dev/null || open "$url"
                else
                    echo "Error: 'open' command not found." >&2
                    exit 1
                fi
            elif ! open_url "$url"; then
                echo "Error: browser opener not found (run: rigz tool wsl -a)." >&2
                exit 1
            fi
            ;;
    esac
}
