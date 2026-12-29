#!/usr/bin/env bash
# Store host-held agent credentials as sbx secrets and pre-approve their bindings for the
# ai-sandbox-host-auth mixin (rigz sbx run -H). The sbx proxy injects them on the wire, so the
# VM only sees placeholders. Without -H, agents sign in inside the sandbox and need none of this.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
CRED_FILE="${SBX_CREDENTIALS_FILE:-$HOME/.config/sbx/credentials.yaml}"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# The steps below store the credentials for the kit of rigz. A module that claims sbx.kit has a
# kit with its own credentials, and its setup runs in their place.
# shellcheck source=modules/sbx/lib/kit.sh
source "$RIGZ_ROOT/modules/sbx/lib/kit.sh"
if sbx_kit_has sbx_kit_setup; then
    sbx_kit_setup "$@"
    exit $?
fi
# shellcheck source=lib/op-helpers.sh
source "$RIGZ_LIB/op-helpers.sh"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx setup [OPTIONS]

Store host-held agent credentials for rigz sbx run -H (wire-injected; never enter the VM).

Options:
  -a, --agent <agent>     Agent to configure (claude|codex|agy|copilot)
  -m, --method <method>   Credential to store (default: key):
                            claude:  key (Console API key) | token (claude setup-token subscription token)
                            codex:   key (OpenAI API key)  | oauth (ChatGPT sign-in on the host; built-in agent, -b)
                            agy:     key (Gemini API key)
                            copilot: key (fine-grained PAT) | gh (gh auth token)
  -r, --ref <op://ref>    1Password reference for key/token methods (default per agent and method)
  -i, --install           Install the user-space sbx CLI and microVM runtime (~/.docker/sbx + ~/.local/bin/sbx)
  -l, --list              List stored sbx secrets and pre-approved bindings
  -x, --remove            Remove the stored secret and binding for the agent and method
  -n, --dry-run           Print the commands without executing
  -h, --help              Show this help message

Examples:
  rigz sbx setup -i
  rigz sbx setup -a claude -m token -r 'op://Private/Claude Code token/credential'
  rigz sbx setup -a copilot -m gh
  rigz sbx setup -a codex -m oauth
  rigz sbx setup -l
EOF
}

agent=""
method="key"
custom_ref=""
action="set"
do_install=0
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
        -m|--method)
            method="${2:-}"
            if [[ -z "$method" ]]; then
                echo "❌ --method requires a value (key|token|oauth|gh)" >&2
                exit 2
            fi
            shift 2
            ;;
        -r|--ref)
            custom_ref="${2:-}"
            if [[ -z "$custom_ref" ]]; then
                echo "❌ --ref requires an op:// reference" >&2
                exit 2
            fi
            shift 2
            ;;
        -i|--install)
            do_install=1
            shift
            ;;
        -l|--list)
            action="list"
            shift
            ;;
        -x|--remove)
            action="remove"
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
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

if [[ "$do_install" -eq 1 ]]; then
    install_args=(--install)
    [[ "$dry_run" -eq 1 ]] && install_args+=(--dry-run)
    bash "$ROOT/modules/sbx/doctor.sh" "${install_args[@]}"
    [[ -z "$agent" && "$action" == "set" ]] && exit 0
fi

if [[ "$action" == "list" ]]; then
    echo "==> sbx secrets:"
    sbx secret ls 2>&1 | sed 's/^/  /'
    echo "==> Pre-approved bindings ($CRED_FILE):"
    if [[ -f "$CRED_FILE" ]]; then
        awk '/^  [a-z-]+:$/ { sub(/:$/, ""); print "  " $1 }' "$CRED_FILE"
    else
        echo "  (none)"
    fi
    exit 0
fi

case "$agent" in
    antigravity|gemini) agent="agy" ;;
    claude|codex|agy|copilot) ;;
    "")
        echo "❌ Pass -a/--agent (claude, codex, agy, or copilot), or -l to list." >&2
        show_usage >&2
        exit 1
        ;;
    *)
        echo "❌ Unsupported agent '$agent' (expected: claude, codex, agy, or copilot)" >&2
        exit 1
        ;;
esac

# service | inject domain | default 1Password reference for each supported agent:method
case "$agent:$method" in
    claude:key)    svc="anthropic";       dom="api.anthropic.com";                 def_ref="${SBX_ANTHROPIC_OP_REF:-op://Private/Anthropic API/credential}" ;;
    claude:token)  svc="anthropic-oauth"; dom="api.anthropic.com";                 def_ref="${SBX_CLAUDE_TOKEN_OP_REF:-op://Private/Claude Code token/credential}" ;;
    codex:key)     svc="openai";          dom="api.openai.com";                    def_ref="${SBX_OPENAI_OP_REF:-op://Private/OpenAI API/credential}" ;;
    codex:oauth)   svc="openai";          dom="";                                  def_ref="" ;;
    agy:key)       svc="google";          dom="generativelanguage.googleapis.com"; def_ref="${SBX_GEMINI_OP_REF:-op://Private/Google AI Studio/credential}" ;;
    # Fine-grained GitHub PAT with the "Copilot Requests" permission
    copilot:key)   svc="github";          dom="api.github.com";                    def_ref="${SBX_COPILOT_OP_REF:-op://Private/GitHub Copilot/credential}" ;;
    copilot:gh)    svc="github";          dom="api.github.com";                    def_ref="" ;;
    *)
        echo "❌ Method '$method' is not supported for $agent (see rigz sbx setup -h)" >&2
        exit 1
        ;;
esac

run() {
    if [[ "$dry_run" -eq 1 ]]; then
        printf '%s\n' "$*"
        return 0
    fi
    "$@"
}

# Keep one binding per service in CRED_FILE; other services' bindings are preserved.
update_binding() {
    local mode="$1" tmp
    if [[ "$dry_run" -eq 1 ]]; then
        echo "# ${mode} binding '$svc' in $CRED_FILE"
        return 0
    fi
    mkdir -p "$(dirname "$CRED_FILE")"
    tmp="$(mktemp)"
    if [[ -f "$CRED_FILE" ]]; then
        # Drop the existing block for this service (its key line and deeper-indented lines)
        awk -v s="  $svc:" '
            $0 == s { skip = 1; next }
            skip && /^    / { next }
            { skip = 0; print }
        ' "$CRED_FILE" > "$tmp"
    else
        echo "bindings:" > "$tmp"
    fi
    if [[ "$mode" == "add" ]]; then
        printf '  %s:\n    apiKey:\n      domains:\n        - %s\n' "$svc" "$dom" >> "$tmp"
    fi
    mv "$tmp" "$CRED_FILE"
    chmod 600 "$CRED_FILE" 2>/dev/null || true
}

if ! command -v sbx &>/dev/null && [[ "$dry_run" -eq 0 ]]; then
    echo "❌ sbx not installed (run: $(sbx_install_hint))" >&2
    exit 1
fi

if [[ "$action" == "remove" ]]; then
    echo "==> Removing sbx secret '$svc' for $agent ($method)..."
    run sbx secret rm "$svc" || true
    [[ -n "$dom" ]] && update_binding remove
    echo "  ✅  Removed '$svc'"
    exit 0
fi

echo "==> Storing host-held $agent credential ($method) as sbx secret '$svc'..."
case "$method" in
    oauth)
        # sbx runs the ChatGPT sign-in on the host; only Docker's built-in Codex agent consumes it
        run sbx secret set openai --oauth
        [[ "$dry_run" -eq 1 ]] || echo "  ✅  Stored ChatGPT OAuth tokens on the host. Use them with: rigz sbx run -a codex -b"
        exit 0
        ;;
    gh)
        if [[ "$dry_run" -eq 0 ]] && ! gh auth status >/dev/null 2>&1; then
            echo "❌ gh is not signed in (run: gh auth login)" >&2
            exit 1
        fi
        # sbx re-runs the command when the secret is used, so the token follows gh's own refresh
        run sbx secret set "$svc" --command "$(command -v gh || echo gh) auth token"
        ;;
    key|token)
        op_ref="${custom_ref:-$def_ref}"
        # sbx re-runs this command on the host to refresh the secret. It must not live inside a
        # writable sandbox mount (an agent could edit it), so call op directly with the account
        # resolved now instead of a script from this repository.
        if [[ "$dry_run" -eq 1 ]]; then
            op_account="<account owning $(op_extract_vault "$op_ref")>"
        elif ! op_account="$(op_resolve_account_for_vault "$op_ref")"; then
            echo "❌ Could not find the 1Password account for '$op_ref' (run: rigz tool op -c)" >&2
            exit 1
        fi
        run sbx secret set "$svc" --command "env OP_BIOMETRIC_UNLOCK_ENABLED=true $(command -v op || echo op) read --account '$op_account' '$op_ref'"
        ;;
esac
update_binding add
[[ "$dry_run" -eq 1 ]] || printf "  ✅  '%s' stored and bound to %s. Start sandboxes with: rigz sbx run -a %s -H\n" "$svc" "$dom" "$agent"
