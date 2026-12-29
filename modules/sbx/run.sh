#!/usr/bin/env bash
# Start or reconnect to an isolated Docker Sandbox (sbx) for the current directory.
# Automatically bridges extra repository mounts (-d, --dir <path[:ro]>) both to the
# sbx microVM (before --) and to the inner AI CLI (--add-dir after --).
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
BUILDER_NAME="${BUILDX_BUILDER:-sbx-kits}"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# The kit of rigz, or that of the module that claims sbx.kit.
# shellcheck source=modules/sbx/lib/kit.sh
source "$ROOT/modules/sbx/lib/kit.sh"
KIT_DIR="$(sbx_kit_path)"
# sbx has no built-in agy agent, so -b runs Docker's published Antigravity kit instead
AGY_BUILTIN_KIT="${SBX_AGY_KIT:-docker.io/sbx/antigravity-kit:latest}"
HOST_AUTH_DIR="$ROOT/modules/sbx/assets/ai-sandbox-host-auth"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx run [OPTIONS] [-- <agent-args>...]

Start or reconnect to an isolated Docker Sandbox for the current directory (supports multi-repo mounts).

Options:
  -a, --agent <agent>      AI CLI to start inside the sandbox: claude, codex, agy, or copilot (default: agy)
  -b, --builtin            Use the built-in sbx agent instead of the repo's v3 kit (agy: Docker's
                           docker.io/sbx/antigravity-kit, override with SBX_AGY_KIT; no RTK/Caveman)
  -d, --dir <path[:ro]>    Mount an additional repository/directory (repeatable; append :ro for read-only)
  -H, --host-auth          Use credentials held on the host (rigz sbx setup) instead of signing in inside the sandbox
                           (claude without a stored key/token: /login in the VM, OAuth tokens kept on the host)
  -Y, --yolo               Skip the agent's permission prompts (the microVM is the boundary; workspace mounts stay writable)
  -e, --env <KEY=VAL>      Pass an environment variable into the sandbox (repeatable)
  -n, --dry-run            Print the resolved sbx run command without executing
  -h, --help               Show this help message

Examples:
  rigz sbx run -a agy
  rigz sbx run -a agy -d ../shared-lib:ro
  rigz sbx run -a claude -b -d ../api-contracts:ro
  rigz sbx run -a agy -b
  rigz sbx run -a codex -H
  rigz sbx run -a claude -Y
EOF
}

agent="agy"
use_builtin=0
host_auth=0
yolo=0
dry_run=0
declare -a dir_specs=()
declare -a env_args=()
declare -a sbx_flags=()
declare -a agent_tail=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -a|--agent)
            agent="${2:-}"
            if [[ -z "$agent" ]]; then
                echo "❌ --agent requires a value (claude|codex|agy|copilot)" >&2
                exit 2
            fi
            shift 2
            ;;
        -b|--builtin)
            use_builtin=1
            shift
            ;;
        -H|--host-auth)
            host_auth=1
            shift
            ;;
        -Y|--yolo)
            yolo=1
            shift
            ;;
        -d|--dir)
            if [[ -z "${2:-}" ]]; then
                echo "❌ --dir requires a path (optionally suffixed with :ro or :rw)" >&2
                exit 2
            fi
            dir_specs+=("$2")
            shift 2
            ;;
        -e|--env)
            if [[ -z "${2:-}" ]]; then
                echo "❌ --env requires KEY=VAL" >&2
                exit 1
            fi
            env_args+=(-e "$2")
            shift 2
            ;;
        --branch|--memory|--cpus)
            if [[ -z "${2:-}" ]]; then
                echo "❌ $1 requires a value" >&2
                exit 2
            fi
            sbx_flags+=("$1" "$2")
            shift 2
            ;;
        --clone|--debug|--quiet|-q)
            sbx_flags+=("$1")
            shift
            ;;
        -n|--dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        --)
            shift
            agent_tail=("$@")
            break
            ;;
        -*)
            echo "Unknown option: $1" >&2
            show_usage >&2
            exit 2
            ;;
        *)
            dir_specs+=("$1")
            shift
            ;;
    esac
done

case "$agent" in
    antigravity) agent="agy" ;;
    claude|codex|agy|copilot) ;;
    *)
        echo "❌ Unsupported agent '$agent' (expected: claude, codex, agy, or copilot)" >&2
        exit 1
        ;;
esac

if [[ "$use_builtin" -eq 0 ]]; then
    sbx_kit_allows "$agent" || exit 1
fi
if [[ "$host_auth" -eq 1 && "$SBX_KIT_OWNER" == 1 ]]; then
    echo "❌ -H/--host-auth extends the kit of rigz; the sandbox kit in use has its own credentials (rigz sbx setup)" >&2
    exit 1
fi

if [[ "$host_auth" -eq 1 && "$use_builtin" -eq 1 ]]; then
    echo "❌ -H/--host-auth extends the repo kit; built-in agents read sbx secrets directly (sbx secret set <service>)" >&2
    exit 1
fi

# Pick the host-auth mixin for the agent from the sbx secrets that rigz sbx setup stored.
# Claude prefers the subscription token over a Console API key, and falls back to /login
# inside the sandbox with the tokens captured on the host. A captured login is stored as
# service 'anthropic' too; sbx marks it "(oauth configured)". Dry runs skip the lookup.
host_auth_mixin() {
    local stored=""
    if [[ "$dry_run" -eq 0 ]] && command -v sbx &>/dev/null; then
        stored="$(sbx secret ls --json 2>/dev/null | jq -r '.secrets[]? | .name + (if (.secret // "" | test("oauth")) then ":oauth" else "" end)' 2>/dev/null || true)"
    fi
    has() { [[ "$dry_run" -eq 1 ]] || grep -qx "$1" <<<"$stored"; }
    case "$agent" in
        claude)
            if has anthropic-oauth; then echo "claude-token"; return 0; fi
            if has anthropic:oauth; then echo "claude-oauth"; return 0; fi
            if has anthropic; then echo "claude-key"; return 0; fi
            echo "ℹ️  No host-held Claude key or token: run /login in Claude Code; sbx keeps the OAuth tokens on the host." >&2
            echo "claude-oauth"
            ;;
        codex)   has openai  || { echo "❌ No host-held OpenAI key. Run: rigz sbx setup -a codex (ChatGPT sign-in: rigz sbx setup -a codex -m oauth, then rigz sbx run -a codex -b)" >&2; return 1; }; echo "codex-key" ;;
        agy)     has google  || { echo "❌ No host-held Gemini key. Run: rigz sbx setup -a agy" >&2; return 1; }; echo "agy-key" ;;
        copilot) has github  || { echo "❌ No host-held GitHub token. Run: rigz sbx setup -a copilot -m gh (or -m key)" >&2; return 1; }; echo "copilot-key" ;;
    esac
}

resolve_path() {
    local raw="$1" suffix="" abs
    case "$raw" in
        *:ro) suffix=":ro"; raw="${raw%:ro}" ;;
        *:rw) suffix="";    raw="${raw%:rw}" ;;
    esac
    raw="${raw/#\~/$HOME}"
    if [[ ! -d "$raw" ]]; then
        echo "❌ Workspace path does not exist or is not a directory: $raw" >&2
        exit 1
    fi
    abs="$(cd -- "$raw" && pwd -P)"
    printf '%s%s\n' "$abs" "$suffix"
}

work_dir="$(pwd -P)"
sbx_name="$(sbx_sandbox_name "$agent" "$work_dir")"

declare -a sbx_ws_paths=("$work_dir")
declare -a inner_cli_dir_flags=()

for spec in "${dir_specs[@]}"; do
    resolved="$(resolve_path "$spec")"
    sbx_ws_paths+=("$resolved")
    clean_abs="${resolved%:ro}"
    # Claude, Codex, and Antigravity CLI all take extra workspace dirs via --add-dir
    inner_cli_dir_flags+=(--add-dir "$clean_abs")
done

if [[ "${#dir_specs[@]}" -gt 0 && "$dry_run" -eq 0 ]] && command -v sbx &>/dev/null; then
    if sbx ls --json 2>/dev/null | jq -e --arg n "$sbx_name" '.vms[]? | select(.name==$n)' >/dev/null 2>&1; then
        printf "⚠️  Sandbox '%s' already exists — workspace mounts are fixed at creation.\n" "$sbx_name" >&2
        printf "   Extra -d/--dir paths are ignored on re-attach. Run 'rigz sbx clean' first to change mounts.\n" >&2
    fi
fi

declare -a cmd=(sbx run --name "$sbx_name")
if [[ "$use_builtin" -eq 1 && "$agent" == "agy" ]]; then
    cmd+=("$AGY_BUILTIN_KIT")
elif [[ "$use_builtin" -eq 1 ]]; then
    cmd+=("$agent")
else
    # sbx takes the kit as the first positional argument (--kit is deprecated for this)
    cmd+=("$KIT_DIR" --kit-arg "agent=$agent")
    sbx_kit_arg_flags "$agent" || exit $?
    cmd+=(${SBX_KIT_ARGS[@]+"${SBX_KIT_ARGS[@]}"})
    if [[ "$host_auth" -eq 1 ]]; then
        # sbx accepts --kit only when creating a sandbox; the mixin chosen then stays with it
        if [[ "$dry_run" -eq 0 ]] && command -v sbx &>/dev/null \
            && sbx ls --json 2>/dev/null | jq -e --arg n "$sbx_name" '.. | objects | select(.name? == $n)' >/dev/null 2>&1; then
            printf "ℹ️  Sandbox %s already exists: reusing the credential it was created with (rigz sbx clean to change it).\n" "$sbx_name" >&2
        else
            mixin="$(host_auth_mixin)" || exit 1
            cmd+=(--kit "$HOST_AUTH_DIR/$mixin")
        fi
    fi
fi

cmd+=(-e "RTK_TELEMETRY_DISABLED=1")
if [[ "${#env_args[@]}" -gt 0 ]]; then
    cmd+=("${env_args[@]}")
fi
if [[ "${#sbx_flags[@]}" -gt 0 ]]; then
    cmd+=("${sbx_flags[@]}")
fi

cmd+=("${sbx_ws_paths[@]}")

if [[ "$yolo" -eq 1 ]]; then
    case "$agent" in
        claude|agy) agent_tail=(--dangerously-skip-permissions ${agent_tail[@]+"${agent_tail[@]}"}) ;;
        codex)      agent_tail=(--dangerously-bypass-approvals-and-sandbox ${agent_tail[@]+"${agent_tail[@]}"}) ;;
        copilot)    agent_tail=(--yolo ${agent_tail[@]+"${agent_tail[@]}"}) ;;
    esac
fi

if [[ "${#inner_cli_dir_flags[@]}" -gt 0 || "${#agent_tail[@]}" -gt 0 ]]; then
    cmd+=(--)
    if [[ "${#inner_cli_dir_flags[@]}" -gt 0 ]]; then
        cmd+=("${inner_cli_dir_flags[@]}")
    fi
    if [[ "${#agent_tail[@]}" -gt 0 ]]; then
        cmd+=("${agent_tail[@]}")
    fi
fi

if [[ "$dry_run" -eq 1 ]]; then
    printf '%s\n' "${cmd[*]}"
    exit 0
fi

# Fail early with the fix when sbx is signed out or has no global network policy;
# sbx itself reports these as "not signed in" or "administrator settings are unavailable".
if ! command -v sbx &>/dev/null; then
    echo "❌ sbx not installed (run: $(sbx_install_hint))" >&2
    exit 1
fi
preflight="$(sbx diagnose --json 2>/dev/null | jq -r '.checks[]? | select((.name=="Authentication" or .name=="Global network policy" or .name=="Daemon") and .status=="fail") | "❌ sbx \(.name): \(.message)\(if (.hint//"")=="" then "" else " (" + .hint + ")" end)"' 2>/dev/null || true)"
if [[ -n "$preflight" ]]; then
    printf '%s\n' "$preflight" >&2
    echo "   Run 'rigz sbx doctor' for the full check." >&2
    exit 1
fi

if [[ "$use_builtin" -eq 0 && "$host_auth" -eq 0 ]] \
    && ! sbx ls --json 2>/dev/null | jq -e --arg n "$sbx_name" '.. | objects | select(.name? == $n)' >/dev/null 2>&1; then
    printf "ℹ️  New sandbox %s: to sign in, %s.\n" "$sbx_name" "$(sbx_sign_in_hint "$agent" "$sbx_name")"
    printf "   The sign-in stays in this sandbox until 'rigz sbx clean'. To keep tokens on the host instead: rigz sbx setup, then rigz sbx run -H.\n"
fi

if [[ "$use_builtin" -eq 0 ]] && command -v docker &>/dev/null; then
    if docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
        export BUILDX_BUILDER="$BUILDER_NAME"
    fi
fi

exec "${cmd[@]}"
