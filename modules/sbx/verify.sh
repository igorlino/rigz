#!/usr/bin/env bash
# Headlessly verify the Docker Sandbox v3 kit (mounts, agent binary, RTK, Caveman, skills, git
# identity, network policy) using sbx create + sbx exec, then report the sign-in status of this
# repository's own sandbox when it exists (no interactive TTY required).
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
# The checks below are those of the kit of rigz; another kit brings its own.
if sbx_kit_has sbx_kit_verify; then
    sbx_kit_verify "$@"
    exit $?
fi
KIT_DIR="$(sbx_kit_path)"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx verify [OPTIONS]

Verify the Docker Sandbox kit and network boundary headlessly via sbx create and sbx exec.

Options:
  -a, --agent <agent>   AI CLI agent to verify inside the sandbox (claude|codex|agy|copilot; default: agy)
  -n, --dry-run         Print verification commands without executing
  -h, --help            Show this help message
EOF
}

agent="agy"
dry_run=0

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
        -n|--dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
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

sbx_kit_allows "$agent" || exit 1
sbx_kit_arg_flags "$agent" || exit $?

probe="sbx-verify-${agent}-$$"
work_dir="$(pwd -P)"

if [[ "$dry_run" -eq 1 ]]; then
    echo "sbx create --name $probe $KIT_DIR --kit-arg agent=$agent $work_dir <ro_dir>:ro"
    echo "sbx exec $probe -- sbx-agent --version"
    echo "sbx exec $probe -- sh -c '! touch <ro_dir>/probe'"
    echo "sbx rm -f $probe"
    exit 0
fi

ro_dir="$(mktemp -d)"
trap 'sbx rm -f "$probe" >/dev/null 2>&1 || true; rm -rf "$ro_dir"' EXIT

if docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
    export BUILDX_BUILDER="$BUILDER_NAME"
fi

echo "==> Creating headless verification sandbox ($probe) for agent '$agent'..."
sbx create --name "$probe" \
    "$KIT_DIR" \
    --kit-arg "agent=$agent" ${SBX_KIT_ARGS[@]+"${SBX_KIT_ARGS[@]}"} \
    "$work_dir" "$ro_dir:ro"

echo "==> [1/5] Checking primary workspace and read-only (:ro) mount enforcement..."
sbx exec -w "$work_dir" "$probe" -- test -d "$work_dir"
if sbx exec "$probe" -- sh -c "touch '$ro_dir/probe' 2>/dev/null"; then
    echo "❌ Write into :ro mount succeeded inside VM (expected EROFS)" >&2
    exit 1
fi
echo "  ✓ Primary workspace mounted and :ro mount rejected writes"

echo "==> [2/5] Checking agent binary and RTK inside sandbox..."
sbx exec "$probe" -- sbx-agent --version
sbx exec "$probe" -- rtk --version

echo "==> [3/5] Checking Caveman rule, linked skills, and git identity..."
case "$agent" in
    claude)  rule_file="/home/agent/.claude/rules/caveman.md"; skills_dir="/home/agent/.claude/skills" ;;
    codex)   rule_file="/home/agent/.codex/AGENTS.md";        skills_dir="/home/agent/.codex/skills" ;;
    agy)     rule_file="/home/agent/.gemini/AGENTS.md";       skills_dir="/home/agent/.agents/skills" ;;
    copilot) rule_file="/home/agent/.copilot/copilot-instructions.md"; skills_dir="/home/agent/.agents/skills" ;;
esac
if ! sbx exec "$probe" -- grep -q "smart caveman" "$rule_file"; then
    echo "❌ Caveman rule missing from $rule_file" >&2
    exit 1
fi
skill_count="$(sbx exec "$probe" -- sh -c "ls '$skills_dir' 2>/dev/null | wc -l" | tr -d '[:space:]')"
# shellcheck disable=SC2016  # expanded inside the VM, not on the host
git_ident="$(sbx exec "$probe" -- sh -c 'echo "$(git config --global user.name) <$(git config --global user.email)>"')"
echo "  ✓ Caveman rule in $rule_file"
if [[ "${skill_count:-0}" -gt 0 ]]; then
    echo "  ✓ $skill_count skill(s) linked in $skills_dir"
else
    echo "  ⚠️  No skills linked in $skills_dir (run: rigz ai skills -i)"
fi
if [[ "$git_ident" == " <>" ]]; then
    echo "  ⚠️  No git identity in the VM (set git config --global user.name/user.email on the host)"
else
    echo "  ✓ git identity: $git_ident"
fi

echo "==> [4/5] Checking network policy enforcement (unlisted host must be blocked with 403)..."
blocked_code="$(sbx exec "$probe" -- curl -s -o /dev/null -w '%{http_code}' https://example.com || true)"
printf "  unlisted host (example.com): HTTP %s\n" "$blocked_code"
if [[ "$blocked_code" != "403" && "$blocked_code" != "000" ]]; then
    echo "❌ Expected unlisted host example.com to be blocked by network policy (got HTTP $blocked_code)" >&2
    exit 1
fi

echo "==> [5/5] Sign-in status of this repository's sandbox..."
repo_sbx="$(sbx_sandbox_name "$agent" "$work_dir")"
if ! sbx ls --json 2>/dev/null | jq -e --arg n "$repo_sbx" '.. | objects | select(.name? == $n)' >/dev/null 2>&1; then
    echo "  ℹ️  $repo_sbx not created yet (rigz sbx run -a $agent prints how to sign in)"
else
    case "$agent" in
        claude) status_cmd=(claude auth status) ;;
        codex)  status_cmd=(codex login status) ;;
        *)      status_cmd=() ;;
    esac
    if [[ "${#status_cmd[@]}" -eq 0 ]]; then
        echo "  ℹ️  $agent has no status command; its sign-in shows when the session starts"
    elif sbx exec "$repo_sbx" -- "${status_cmd[@]}" >/dev/null 2>&1; then
        echo "  ✓ $repo_sbx is signed in"
    else
        echo "  ⚠️  $repo_sbx is not signed in: start it with rigz sbx run -a $agent, then $(sbx_sign_in_hint "$agent" "$repo_sbx")"
    fi
fi

echo "✅ Sandbox verification passed for '$agent'."
