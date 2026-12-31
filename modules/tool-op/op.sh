#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-op/op.sh
# 1Password CLI ('op') biometric workflow with automatic multi-account vault routing,
# agent-safe byte-length verification, subprocess injection (op run), and template rendering (op inject).

CALLER_PWD="$PWD"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/op-helpers.sh
source "$RIGZ_LIB/op-helpers.sh"

show_usage() {
    cat <<'EOF'
Usage: rigz tool op [OPTIONS] [-- COMMAND...]

Options:
  -c, --check              Verify 1Password CLI installation and configured accounts (default)
  -l, --list               List all configured 1Password accounts and their shorthand/URLs
  -s, --signin             Test biometric unlock across configured 1Password account(s)
  -w, --warm               Warm biometric session before a batch of reads
  -r, --read <op://ref>    Resolve a 1Password secret reference (auto-routes account by vault)
  -V, --verify <op://ref>  Agent-safe verification: prints byte length & account, never the secret
  -e, --exec               Run command after '--' with op:// env file injected via 'op run'
  -f, --env-file <file>    1Password reference file for --exec (default: .op.refs or .op.env)
  -i, --inject <tpl>       Render an op:// template file via 'op inject' (requires -o/--out)
  -o, --out <file>         Output file path for --inject or --read (created with 0600 permissions)
  -a, --account <acct>     Override auto-routing with a specific 1Password account URL/UUID
  -h, --help               Show this help message

Without options, runs --check.
EOF
}

ensure_op() {
    if ! command -v op &>/dev/null; then
        if platform_is_macos; then
            echo "  ❌  1Password CLI ('op') not found — install via: brew install --cask 1password-cli" >&2
        else
            if platform_has_windows_host && find_op_exe >/dev/null; then
                echo "  ❌  1Password CLI is installed on Windows ($(find_op_exe)), and this shell has no 'op' command for it — run: rigz setup tool-wsl" >&2
            elif platform_has_windows_host; then
                echo "  ❌  1Password CLI ('op') not found — install via: rigz apps install -k 1password-cli (or winget install AgileBits.1Password.CLI)" >&2
            else
                echo "  ❌  1Password CLI ('op') not found — install it: https://developer.1password.com/docs/cli/get-started/" >&2
            fi
        fi
        return 1
    fi
}

get_accounts_output() {
    local out=""
    out="$(op account list 2>/dev/null | tr -d '\r' || true)"
    # Retry once for desktop app sync settle-race
    if [[ -z "$out" ]]; then
        out="$(op account list 2>/dev/null | tr -d '\r' || true)"
    fi
    printf '%s' "$out"
}

# On WSL2, explain why op/SSH may fail: the Windows 1Password app must run with both the CLI
# integration and the SSH agent enabled. Informational only; the real pass/fail stays with the checks below.
diagnose_1password_host() {
    command -v tasklist.exe &>/dev/null || return 0
    # Capture first: piping tasklist into grep -q SIGPIPEs it under pipefail and reads as "not running".
    local procs
    procs="$(tasklist.exe 2>/dev/null </dev/null | tr -d '\r' || true)"
    if grep -qi '^1Password\.exe' <<<"$procs"; then
        echo "  ✅  1Password desktop app:  running on Windows"
    else
        echo "  ⚠️   1Password desktop app:  not running — start and unlock it, then sign in to every account"
    fi
    if command -v ssh-add.exe &>/dev/null; then
        local keys rc
        set +e
        keys="$(timeout 3 ssh-add.exe -l </dev/null 2>&1 | tr -d '\r')"
        rc=$?
        set -e
        if [[ "$rc" -eq 0 ]]; then
            echo "  ✅  SSH agent (Windows):    reachable, $(printf '%s\n' "$keys" | wc -l | tr -d ' ') key(s)"
        elif [[ "$keys" == *"no identities"* ]]; then
            echo "  ✅  SSH agent (Windows):    reachable, no keys yet (add SSH keys to 1Password)"
        else
            echo "  ⚠️   SSH agent (Windows):    not reachable — 1Password > Settings > Developer > 'Use the SSH agent'; also stop the Windows 'OpenSSH Authentication Agent' service (Stop-Service ssh-agent; Set-Service ssh-agent -StartupType Disabled) so 1Password can own the pipe"
        fi
    fi
}

check_op() {
    local target_acct="${1:-${OP_ACCOUNT:-}}"
    echo "==> Checking 1Password CLI & accounts..."
    if ! ensure_op; then
        return 1
    fi

    printf "  ✅  op CLI installed:       v%s\n" "$(op --version 2>/dev/null || echo "unknown")"
    diagnose_1password_host

    local acct_out
    acct_out="$(get_accounts_output)"
    local acct_lines
    acct_lines="$(printf '%s\n' "$acct_out" | awk 'NR>1 && NF>0')"

    if [[ -z "$acct_lines" ]]; then
        echo "  ❌  No 1Password accounts linked to CLI"
        echo "      Open 1Password Desktop -> Settings -> Developer -> enable 'Integrate with 1Password CLI'"
        echo "      Then unlock the app and sign in to each account; re-run: rigz tool op -c"
        return 1
    fi

    local count=0
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local url email acct_id
        url="$(awk '{print $1}' <<<"$line")"
        email="$(awk '{print $2}' <<<"$line")"
        acct_id="$(awk '{print $3}' <<<"$line")"
        if [[ -n "$target_acct" && "$line" != *"$target_acct"* ]]; then
            continue
        fi
        count=$((count + 1))
        printf "  ✅  Account #%d configured:  %s (%s) [id: %s]\n" "$count" "$email" "$url" "$acct_id"
    done <<< "$acct_lines"

    if [[ -n "$target_acct" && "$count" -eq 0 ]]; then
        printf "  ❌  Target 1Password account '%s' not found in 'op account list'\n" "$target_acct"
        return 1
    fi

    return 0
}

list_op() {
    ensure_op
    echo "==> Configured 1Password Accounts:"
    local acct_out
    acct_out="$(get_accounts_output)"
    if [[ -z "$acct_out" ]]; then
        echo "  (no accounts configured)"
        return 1
    fi
    printf '%s\n' "$acct_out"
}

signin_op() {
    local target_acct="${1:-${OP_ACCOUNT:-}}"
    ensure_op
    echo "==> Verifying 1Password biometric session..."

    local acct_out
    acct_out="$(get_accounts_output)"
    local acct_lines
    acct_lines="$(printf '%s\n' "$acct_out" | awk 'NR>1 && NF>0')"

    if [[ -z "$acct_lines" ]]; then
        echo "❌ No 1Password accounts found in 'op account list'." >&2
        return 1
    fi

    local rc=0
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local url email
        url="$(awk '{print $1}' <<<"$line")"
        email="$(awk '{print $2}' <<<"$line")"
        if [[ -n "$target_acct" && "$line" != *"$target_acct"* ]]; then
            continue
        fi
        printf "  → Testing biometric unlock for %s (%s)...\n" "$email" "$url"
        if OP_BIOMETRIC_UNLOCK_ENABLED=true op whoami --account "$url" >/dev/null 2>&1; then
            printf "  ✅  Authenticated: %s (%s)\n" "$email" "$url"
        else
            printf "  ❌  Biometric unlock failed or not signed in for %s (%s)\n" "$email" "$url"
            rc=1
        fi
    done <<< "$acct_lines"

    return "$rc"
}

mode="check"
target_account=""
secret_ref=""
env_file=""
tpl_file=""
out_file=""
exec_args=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            mode="check"
            shift
            ;;
        -l|--list)
            mode="list"
            shift
            ;;
        -s|--signin|-w|--warm)
            mode="signin"
            shift
            ;;
        -r|--read)
            mode="read"
            secret_ref="${2:-}"
            shift 2
            ;;
        -V|--verify)
            mode="verify"
            secret_ref="${2:-}"
            shift 2
            ;;
        -e|--exec)
            mode="exec"
            shift
            ;;
        -f|--env-file)
            env_file="${2:-}"
            shift 2
            ;;
        -i|--inject)
            mode="inject"
            tpl_file="${2:-}"
            shift 2
            ;;
        -o|--out)
            out_file="${2:-}"
            shift 2
            ;;
        -a|--account)
            target_account="${2:-}"
            shift 2
            ;;
        --)
            shift
            exec_args=("$@")
            break
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            if [[ "$mode" == "exec" ]]; then
                exec_args=("$@")
                break
            fi
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

if [[ -n "$target_account" ]]; then
    export OP_ACCOUNT_FULL="$target_account"
fi

case "$mode" in
    check)
        check_op "$target_account"
        ;;
    list)
        list_op
        ;;
    signin)
        signin_op "$target_account"
        ;;
    read)
        ensure_op
        if [[ -z "$secret_ref" ]]; then
            echo "❌ --read requires an op://<Vault>/<Item>/<field> reference" >&2
            exit 2
        fi
        if [[ -n "$out_file" ]]; then
            op_read_to_file "$secret_ref" "$out_file"
            acct="$(op_resolve_account_for_vault "$secret_ref")"
            printf "  ✅  Wrote secret from %s to %s (0600, account: %s)\n" "$secret_ref" "$out_file" "$acct" >&2
        else
            op_read_with_retry "$secret_ref"
        fi
        ;;
    verify)
        ensure_op
        if [[ -z "$secret_ref" ]]; then
            echo "❌ --verify requires an op://<Vault>/<Item>/<field> reference" >&2
            exit 2
        fi
        acct="$(op_resolve_account_for_vault "$secret_ref")"
        len="$(op_preflight_len "$secret_ref")"
        printf "  ✅  Verified %s (%s bytes, account: %s)\n" "$secret_ref" "$len" "$acct"
        ;;
    exec)
        ensure_op
        cd "$CALLER_PWD"
        if [[ -z "$env_file" ]]; then
            if [[ -f ".op.refs" ]]; then
                env_file=".op.refs"
            elif [[ -f ".op.env" ]]; then
                env_file=".op.env"
            else
                echo "❌ No env reference file found (.op.refs or .op.env); specify one with -f <file>" >&2
                exit 1
            fi
        fi
        if [[ ${#exec_args[@]} -eq 0 ]]; then
            echo "❌ --exec requires a command to run (e.g. rigz tool op -e -f .op.refs -- npm test)" >&2
            exit 2
        fi
        op_run_biometric "$env_file" "${exec_args[@]}"
        ;;
    inject)
        ensure_op
        cd "$CALLER_PWD"
        if [[ -z "$tpl_file" || -z "$out_file" ]]; then
            echo "❌ --inject requires both -i <template> and -o <output-file>" >&2
            exit 1
        fi
        op_inject_biometric "$tpl_file" "$out_file"
        acct="$(op_resolve_account_for_vault "$tpl_file")"
        printf "  ✅  Rendered %s -> %s (0600, account: %s)\n" "$tpl_file" "$out_file" "$acct"
        ;;
esac
