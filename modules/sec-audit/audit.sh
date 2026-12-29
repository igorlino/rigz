#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/sec-audit/audit.sh
# Local-first security auditor: native ecosystem dependencies, git secrets,
# workstation credential hygiene, and macOS security posture.

CALLER_PWD="$PWD"
ROOT="$RIGZ_ROOT"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=modules/sec-distrust/lib/ca-trust.sh
source "$ROOT/modules/sec-distrust/lib/ca-trust.sh"

# The version of govulncheck that `go run` fetches when the tool is not installed.
GOVULNCHECK_PIN="golang.org/x/vuln/cmd/govulncheck@v1.10.0"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RESET=$'\033[0m'
    BOLD=$'\033[1m'
    RED=$'\033[31m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
else
    RESET=""
    BOLD=""
    RED=""
    GREEN=""
    YELLOW=""
fi

show_usage() {
    cat <<'EOF'
Usage: rigz sec audit [OPTIONS]

Options:
  -s, --scope <scope> Run one audit scope: all|deps|secrets|perms|tls|macos
                      (aliases: git=secrets, workstation=perms, actions=deps)
  -a, --all           Run all security audits (deps, git secrets, workstation hygiene, TLS/CA trust, macOS posture) (default)
  -d, --deps          Auto-detect repo manifests and run native ecosystem dependency audits
                      (npm/pnpm/yarn, govulncheck, pip-audit/uv, cargo audit, GitHub Actions)
  -f, --fix           Auto-remediate vulnerable dependencies or file permissions (chmod 600/700)
  -g, --secrets       Scan git working tree and commit history for leaked secrets (gitleaks / regex fallback; alias: --git)
  -w, --perms         Audit workstation credential permissions (0600), SSH keys, and shell config token leaks (alias: --workstation)
  -t, --tls           Audit TLS verification bypasses (env/rc files), CA bundles, and compromised CA distrust
  -m, --macos         Verify macOS FileVault, Application Firewall, Gatekeeper, and SIP status
  -i, --install       Install recommended local audit tools via Homebrew (gitleaks, govulncheck, zizmor)
  -j, --json          Output structured JSON report (clean stdout for agent/CI parsing)
  -h, --help          Show this help message

Without options, runs --all.
EOF
}

JSON_CHECKS="[]"

record_check() {
    local section="$1" name="$2" status="$3" detail="${4:-}" fix="${5:-}"
    if [[ "${json_out:-false}" == "true" ]]; then
        JSON_CHECKS="$(jq -nc \
            --argjson arr "$JSON_CHECKS" \
            --arg section "$section" \
            --arg name "$name" \
            --arg status "$status" \
            --arg detail "$detail" \
            --arg fix "$fix" \
            '$arr + [{section: $section, name: $name, status: $status, detail: $detail} + (if $fix != "" then {fix: $fix} else {} end)]')"
    fi
}

install_audit_tools() {
    echo "${BOLD}==> Installing recommended local security audit tools via Homebrew...${RESET}"
    if ! command -v brew &>/dev/null; then
        echo "  ❌  Homebrew not found. Install Homebrew first: https://brew.sh/" >&2
        return 1
    fi

    local tools=(gitleaks govulncheck zizmor)
    for t in "${tools[@]}"; do
        if command -v "$t" &>/dev/null; then
            printf "  ✅  %-14s already installed (%s)\n" "$t" "$(command -v "$t")"
        else
            echo "  → Installing $t..."
            brew install "$t" || printf "  ⚠️   Failed to install %s\n" "$t"
        fi
    done
}

audit_deps() {
    local do_fix="${1:-false}"
    local rc=0
    local detected=0
    local step_rc=0

    [[ "$json_out" != "true" ]] && printf "${BOLD}==> [Dependencies] Auditing ecosystem manifests in %s...${RESET}\n" "$CALLER_PWD"
    cd "$CALLER_PWD"

    if [[ -f "package-lock.json" || -f "npm-shrinkwrap.json" ]]; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → Node.js (npm) lockfile detected"
        if [[ "$do_fix" == "true" ]]; then
            npm audit fix >/dev/null 2>&1 || step_rc=$?
        elif [[ "$json_out" == "true" ]]; then
            npm audit --audit-level=high >/dev/null 2>&1 || step_rc=$?
        else
            npm audit --audit-level=high || step_rc=$?
        fi
        if [[ "$step_rc" -eq 0 ]]; then
            record_check "deps" "npm" "pass" "npm audit passed"
        else
            rc=$step_rc
            record_check "deps" "npm" "fail" "npm audit reported high/critical vulnerabilities" "rigz sec audit -d -f"
        fi
    elif [[ -f "pnpm-lock.yaml" ]]; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → Node.js (pnpm) lockfile detected"
        if command -v pnpm &>/dev/null; then
            if [[ "$json_out" == "true" ]]; then
                pnpm audit --audit-level=high >/dev/null 2>&1 || step_rc=$?
            else
                pnpm audit --audit-level=high || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "pnpm" "pass" "pnpm audit passed"
            else
                rc=$step_rc
                record_check "deps" "pnpm" "fail" "pnpm audit reported vulnerabilities"
            fi
        else
            [[ "$json_out" != "true" ]] && echo "  ⚠️   pnpm not found on PATH; skipping pnpm audit"
            record_check "deps" "pnpm" "skip" "pnpm not found on PATH"
        fi
    elif [[ -f "yarn.lock" ]]; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → Node.js (yarn) lockfile detected"
        if command -v yarn &>/dev/null; then
            if [[ "$json_out" == "true" ]]; then
                yarn npm audit --severity high >/dev/null 2>&1 || yarn audit --level high >/dev/null 2>&1 || step_rc=$?
            else
                yarn npm audit --severity high 2>/dev/null || yarn audit --level high || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "yarn" "pass" "yarn audit passed"
            else
                rc=$step_rc
                record_check "deps" "yarn" "fail" "yarn audit reported vulnerabilities"
            fi
        else
            [[ "$json_out" != "true" ]] && echo "  ⚠️   yarn not found on PATH; skipping yarn audit"
            record_check "deps" "yarn" "skip" "yarn not found on PATH"
        fi
    fi

    if [[ -f "go.mod" ]]; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → Go module (go.mod) detected"
        if command -v govulncheck &>/dev/null; then
            if [[ "$json_out" == "true" ]]; then
                govulncheck ./... >/dev/null 2>&1 || step_rc=$?
            else
                govulncheck ./... || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "govulncheck" "pass" "govulncheck passed"
            else
                rc=$step_rc
                record_check "deps" "govulncheck" "fail" "govulncheck reported vulnerabilities"
            fi
        elif command -v go &>/dev/null; then
            # One exact version, never @latest: a new release, or a compromised one, would run
            # on the next call without a review. Raise the pin on purpose.
            [[ "$json_out" != "true" ]] && echo "  → Running govulncheck via 'go run $GOVULNCHECK_PIN'..."
            if [[ "$json_out" == "true" ]]; then
                go run "$GOVULNCHECK_PIN" ./... >/dev/null 2>&1 || step_rc=$?
            else
                go run "$GOVULNCHECK_PIN" ./... || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "govulncheck" "pass" "govulncheck passed"
            else
                rc=$step_rc
                record_check "deps" "govulncheck" "fail" "govulncheck reported vulnerabilities"
            fi
        else
            [[ "$json_out" != "true" ]] && echo "  ⚠️    neither govulncheck nor go found on PATH (run 'rigz sec audit -i')"
            record_check "deps" "govulncheck" "skip" "neither govulncheck nor go found on PATH" "rigz sec audit -i"
        fi
    fi

    if [[ -f "pyproject.toml" || -f "requirements.txt" || -f "uv.lock" ]]; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → Python project detected"
        if command -v pip-audit &>/dev/null; then
            if [[ "$do_fix" == "true" ]]; then
                pip-audit --fix >/dev/null 2>&1 || step_rc=$?
            elif [[ "$json_out" == "true" ]]; then
                pip-audit >/dev/null 2>&1 || step_rc=$?
            else
                pip-audit || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "pip-audit" "pass" "pip-audit passed"
            else
                rc=$step_rc
                record_check "deps" "pip-audit" "fail" "pip-audit reported vulnerabilities" "rigz sec audit -d -f"
            fi
        elif command -v uvx &>/dev/null; then
            [[ "$json_out" != "true" ]] && echo "  → Running pip-audit via uvx..."
            if [[ "$json_out" == "true" ]]; then
                uvx pip-audit >/dev/null 2>&1 || step_rc=$?
            else
                uvx pip-audit || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "pip-audit" "pass" "pip-audit passed"
            else
                rc=$step_rc
                record_check "deps" "pip-audit" "fail" "pip-audit reported vulnerabilities"
            fi
        else
            [[ "$json_out" != "true" ]] && echo "  ℹ️   Install pip-audit ('pipx install pip-audit' or 'uv tool install pip-audit') for Python CVE checks"
            record_check "deps" "pip-audit" "skip" "pip-audit not installed"
        fi
    fi

    if [[ -f "Cargo.lock" ]]; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → Rust (Cargo.lock) detected"
        if command -v cargo-audit &>/dev/null; then
            if [[ "$json_out" == "true" ]]; then
                cargo audit >/dev/null 2>&1 || step_rc=$?
            else
                cargo audit || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "cargo-audit" "pass" "cargo audit passed"
            else
                rc=$step_rc
                record_check "deps" "cargo-audit" "fail" "cargo audit reported vulnerabilities"
            fi
        else
            [[ "$json_out" != "true" ]] && echo "  ℹ️   Install cargo-audit ('cargo install cargo-audit') for Rust CVE checks"
            record_check "deps" "cargo-audit" "skip" "cargo-audit not installed"
        fi
    fi

    if [[ -d ".github/workflows" ]] && compgen -G ".github/workflows/*.yml" >/dev/null || compgen -G ".github/workflows/*.yaml" >/dev/null; then
        detected=1
        step_rc=0
        [[ "$json_out" != "true" ]] && echo "  → GitHub Actions workflows detected (.github/workflows)"
        if command -v zizmor &>/dev/null; then
            if [[ "$json_out" == "true" ]]; then
                zizmor .github/workflows >/dev/null 2>&1 || step_rc=$?
            else
                zizmor .github/workflows || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "zizmor" "pass" "GitHub Actions workflow audit passed"
            else
                rc=$step_rc
                record_check "deps" "zizmor" "fail" "zizmor reported GitHub Actions workflow issues"
            fi
        elif command -v actionlint &>/dev/null; then
            if [[ "$json_out" == "true" ]]; then
                actionlint >/dev/null 2>&1 || step_rc=$?
            else
                actionlint || step_rc=$?
            fi
            if [[ "$step_rc" -eq 0 ]]; then
                record_check "deps" "actionlint" "pass" "actionlint passed"
            else
                rc=$step_rc
                record_check "deps" "actionlint" "fail" "actionlint reported issues"
            fi
        else
            [[ "$json_out" != "true" ]] && echo "  ℹ️   Install zizmor ('rigz sec audit -i') to audit GitHub Actions workflows for injection & unpinned actions"
            record_check "deps" "github-actions" "skip" "zizmor not installed" "rigz sec audit -i"
        fi
    fi

    if [[ "$detected" -eq 0 ]]; then
        [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  No package manifests detected in %s${RESET}\n" "$(basename "$CALLER_PWD")"
        record_check "deps" "manifests" "pass" "No package manifests detected in $(basename "$CALLER_PWD")"
    elif [[ "$rc" -eq 0 ]]; then
        [[ "$json_out" != "true" ]] && printf '  %s✅  All detected dependency audits passed%s\n' "$GREEN" "$RESET"
    else
        [[ "$json_out" != "true" ]] && printf "  ${RED}❌  Dependency audit reported vulnerabilities (exit code %d)${RESET}\n" "$rc"
    fi

    return "$rc"
}

audit_git_secrets() {
    local rc=0
    [[ "$json_out" != "true" ]] && printf "${BOLD}==> [Git Secrets] Scanning repository in %s...${RESET}\n" "$CALLER_PWD"
    cd "$CALLER_PWD"

    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
        [[ "$json_out" != "true" ]] && echo "  ℹ️   Not inside a git repository; skipping git secret scan."
        record_check "git" "repo" "skip" "Not inside a git repository"
        return 0
    fi

    if command -v gitleaks &>/dev/null; then
        [[ "$json_out" != "true" ]] && echo "  → Running gitleaks working-tree & staged scan..."
        if gitleaks protect --staged --no-banner >/dev/null 2>&1; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  gitleaks staged check passed (0 secrets)%s\n' "$GREEN" "$RESET"
            record_check "git" "gitleaks-staged" "pass" "0 secrets in staged changes"
        else
            [[ "$json_out" != "true" ]] && printf '  %s❌  gitleaks detected potential secrets in staged changes%s\n' "$RED" "$RESET"
            record_check "git" "gitleaks-staged" "fail" "gitleaks detected potential secrets in staged changes"
            rc=1
        fi

        [[ "$json_out" != "true" ]] && echo "  → Running gitleaks recent commit history check (last 50 commits)..."
        if gitleaks detect --log-opts="-n 50" --no-banner >/dev/null 2>&1; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  gitleaks commit history check passed%s\n' "$GREEN" "$RESET"
            record_check "git" "gitleaks-history" "pass" "0 secrets in recent commit history (last 50 commits)"
        else
            [[ "$json_out" != "true" ]] && printf '  %s❌  gitleaks detected potential secrets in recent git history%s\n' "$RED" "$RESET"
            record_check "git" "gitleaks-history" "fail" "gitleaks detected potential secrets in recent git history"
            rc=1
        fi
    else
        [[ "$json_out" != "true" ]] && echo "  → gitleaks not installed (using built-in high-confidence token pattern scan; run 'rigz sec audit -i' for gitleaks)..."
        local token_regex='(glpat-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,}|xox[baprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA|OPENSSH|EC|PGP) PRIVATE KEY-----)'
        local matches
        matches="$(git grep -I -n -E "$token_regex" 2>/dev/null || true)"
        if [[ -n "$matches" ]]; then
            local redacted
            redacted="$(echo "$matches" | sed -E 's/([A-Za-z0-9_-]{8})[A-Za-z0-9_-]+/\1***REDACTED***/g')"
            if [[ "$json_out" != "true" ]]; then
                printf '  %s❌  Found high-confidence secret pattern(s) in tracked files:%s\n' "$RED" "$RESET"
                # shellcheck disable=SC2001  # sed indents every line of a list
                sed 's/^/      /' <<<"$redacted"
            fi
            record_check "git" "tracked-secrets" "fail" "$redacted"
            rc=1
        else
            [[ "$json_out" != "true" ]] && printf '  %s✅  No high-confidence secret patterns found in tracked git files%s\n' "$GREEN" "$RESET"
            record_check "git" "tracked-secrets" "pass" "No high-confidence secret patterns in tracked files"
        fi

        local sensitive_tracked
        sensitive_tracked="$(git ls-files | grep -E '(^|/)\.env(\.local|\.production)?$|(^|/)\.netrc$' || true)"
        if [[ -n "$sensitive_tracked" ]]; then
            if [[ "$json_out" != "true" ]]; then
                printf '  %s⚠️   Sensitive env/credential file(s) are tracked by git:%s\n' "$YELLOW" "$RESET"
                # shellcheck disable=SC2001  # sed indents every line of a list
                sed 's/^/      /' <<<"$sensitive_tracked"
            fi
            record_check "git" "sensitive-files" "fail" "$sensitive_tracked"
            rc=1
        else
            [[ "$json_out" != "true" ]] && printf '  %s✅  No .env.local or .netrc files tracked in git%s\n' "$GREEN" "$RESET"
            record_check "git" "sensitive-files" "pass" "No .env.local or .netrc files tracked in git"
        fi
    fi

    return "$rc"
}

check_perm_strict() {
    local file="$1"
    local label="${2:-$1}"
    local do_fix="${3:-false}"
    if [[ ! -f "$file" ]]; then
        return 0
    fi
    local perm
    perm="$(file_perm_octal "$file")"
    if [[ "$perm" == "600" || "$perm" == "400" ]]; then
        [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  %-42s permissions 0%s${RESET}\n" "$label" "$perm"
        record_check "workstation" "perm:${label}" "pass" "0${perm}"
        return 0
    elif [[ "$do_fix" == "true" ]]; then
        chmod 600 "$file"
        [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  %-42s fixed permissions 0%s -> 0600${RESET}\n" "$label" "$perm"
        record_check "workstation" "perm:${label}" "fixed" "0${perm} -> 0600"
        return 0
    else
        [[ "$json_out" != "true" ]] && printf "  ${RED}❌  %-42s permissions 0%s (expected 0600 — run: rigz sec audit -w -f)${RESET}\n" "$label" "$perm"
        record_check "workstation" "perm:${label}" "fail" "0${perm} (expected 0600)" "rigz sec audit -w -f"
        return 1
    fi
}

audit_workstation() {
    local do_fix="${1:-false}"
    local rc=0
    [[ "$json_out" != "true" ]] && printf '%s==> [Workstation] Auditing local credential files, SSH keys, and shell configs...%s\n' "$BOLD" "$RESET"

    local cred_files=(
        "$HOME/.netrc"
        "$HOME/projects/.envrc"
        "$HOME/projects/.npmrc"
        "$HOME/.npmrc"
        "$HOME/.env"
    )

    for f in "${cred_files[@]}"; do
        check_perm_strict "$f" "${f/#$HOME/\~}" "$do_fix" || rc=1
    done

    if [[ -d "$HOME/.ssh" ]]; then
        local ssh_dir="$HOME/.ssh"
        local ssh_dir_perm ssh_label="${ssh_dir/#$HOME/\~}"
        ssh_dir_perm="$(file_perm_octal "$ssh_dir")"
        if [[ "$ssh_dir_perm" == "700" ]]; then
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  %-42s permissions 0700${RESET}\n" "$ssh_label"
            record_check "workstation" "perm:${ssh_label}" "pass" "0700"
        elif [[ "$do_fix" == "true" ]]; then
            chmod 700 "$ssh_dir"
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  %-42s fixed permissions 0%s -> 0700${RESET}\n" "$ssh_label" "$ssh_dir_perm"
            record_check "workstation" "perm:${ssh_label}" "fixed" "0${ssh_dir_perm} -> 0700"
        else
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  %-42s permissions 0%s (expected 0700 — run: rigz sec audit -w -f)${RESET}\n" "$ssh_label" "$ssh_dir_perm"
            record_check "workstation" "perm:${ssh_label}" "fail" "0${ssh_dir_perm} (expected 0700)" "rigz sec audit -w -f"
            rc=1
        fi

        # Any file with a PEM/OpenSSH private-key header, regardless of name (id_*, github_ed25519, ...)
        local keyfile
        for keyfile in "$ssh_dir"/*; do
            [[ -f "$keyfile" ]] || continue
            [[ "$keyfile" == *.pub ]] && continue
            # grep -c reads all of its input, so the pipe has no early exit to race with.
            [[ "$(head -c 4096 "$keyfile" 2>/dev/null | grep -ac -- '-----BEGIN .*PRIVATE KEY-----')" -gt 0 ]] || continue
            check_perm_strict "$keyfile" "${keyfile/#$HOME/\~}" "$do_fix" || rc=1
        done
    fi

    local token_regex='(glpat-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{50,}|xox[baprs]-[A-Za-z0-9-]{10,}|sk-ant-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16})'
    local shell_files=("$HOME/.zshrc" "$HOME/.zshenv" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.gitconfig")
    local shell_leaks=0 secret_env

    for sf in "${shell_files[@]}"; do
        [[ -f "$sf" ]] || continue
        if grep -qE "$token_regex" "$sf" 2>/dev/null; then
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  Plaintext token pattern found in %s (migrate to 1Password op:// reference)${RESET}\n" "${sf/#$HOME/\~}"
            record_check "workstation" "shell-tokens:${sf/#$HOME/\~}" "fail" "Plaintext token pattern found"
            shell_leaks=1
            rc=1
        fi
        # A secret assignment that is not an op:// reference. The lines are captured first:
        # grep -q on a pipe exits early and races with the producer under pipefail.
        secret_env="$(grep -E '^[[:space:]]*(export[[:space:]]+)?[A-Z0-9_]*(TOKEN|API_KEY|SECRET|PASSWORD)=["'\'']?[^$"'\''[:space:]#]+' "$sf" 2>/dev/null || true)"
        if [[ -n "$secret_env" ]]; then
            if grep -vq 'op://' <<<"$secret_env"; then
                [[ "$json_out" != "true" ]] && printf "  ${YELLOW}⚠️   Plaintext secret env var assignment in %s (use 'rigz tool op -e' instead of exporting secrets)${RESET}\n" "${sf/#$HOME/\~}"
                record_check "workstation" "shell-plaintext-env:${sf/#$HOME/\~}" "warn" "Plaintext secret env var in ${sf/#$HOME/\~}" "rigz tool op -e"
            fi
        fi
    done
    if [[ "$shell_leaks" -eq 0 ]]; then
        [[ "$json_out" != "true" ]] && printf '  %s✅  No hardcoded tokens (ghp/glpat/sk-ant/AKIA) in shell profiles or ~/.gitconfig%s\n' "$GREEN" "$RESET"
        record_check "workstation" "shell-tokens" "pass" "No hardcoded tokens in shell profiles or ~/.gitconfig"
    fi

    local gpg_sign
    gpg_sign="$(git config --global --get commit.gpgsign 2>/dev/null || echo "false")"
    if [[ "$gpg_sign" == "true" ]]; then
        [[ "$json_out" != "true" ]] && printf '  %s✅  Git global commit signing enabled (commit.gpgsign=true)%s\n' "$GREEN" "$RESET"
        record_check "workstation" "git-gpgsign" "pass" "commit.gpgsign=true"
    else
        [[ "$json_out" != "true" ]] && printf "  ${YELLOW}ℹ️   Git global commit signing is not enabled (commit.gpgsign=%s)${RESET}\n" "$gpg_sign"
        record_check "workstation" "git-gpgsign" "info" "commit.gpgsign=${gpg_sign}"
    fi

    local vscode_settings
    if platform_is_macos; then
        vscode_settings="$HOME/Library/Application Support/Code/User/settings.json"
    else
        vscode_settings="${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/settings.json"
    fi
    # The two checks of VS Code need its module, which a machine without a desktop does not have.
    if module_enabled tool-vscode && [[ -f "$vscode_settings" ]] && command -v jq &>/dev/null; then
        local trust_enabled untrusted_mode
        trust_enabled="$(jq -r 'if .["security.workspace.trust.enabled"] == false then "false" else "true" end' "$vscode_settings" 2>/dev/null || echo "true")"
        untrusted_mode="$(jq -r '.["security.workspace.trust.untrustedFiles"] // "prompt"' "$vscode_settings" 2>/dev/null || echo "prompt")"
        if [[ "$trust_enabled" == "false" || "$untrusted_mode" == "open" ]]; then
            if [[ "$do_fix" == "true" ]]; then
                bash "$ROOT/modules/tool-vscode/vscode.sh" --settings >/dev/null 2>&1 || true
                [[ "$json_out" != "true" ]] && printf '  %s✅  VS Code Workspace Trust settings remediated (enabled=true, untrustedFiles=prompt)%s\n' "$GREEN" "$RESET"
                record_check "workstation" "vscode-trust" "fixed" "enabled=true, untrustedFiles=prompt"
            else
                [[ "$json_out" != "true" ]] && printf "  ${RED}❌  VS Code Workspace Trust unsafe (enabled=%s, untrustedFiles=%s — run: rigz tool vscode -s)${RESET}\n" "$trust_enabled" "$untrusted_mode"
                record_check "workstation" "vscode-trust" "fail" "enabled=${trust_enabled}, untrustedFiles=${untrusted_mode}" "rigz tool vscode -s"
                rc=1
            fi
        else
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  VS Code Workspace Trust enabled (untrustedFiles=%s)${RESET}\n" "$untrusted_mode"
            record_check "workstation" "vscode-trust" "pass" "enabled=true, untrustedFiles=${untrusted_mode}"
        fi
    fi

    if module_enabled tool-vscode && { command -v code &>/dev/null || [[ -x "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" ]]; }; then
        local vscode_check_out
        if vscode_check_out="$(bash "$ROOT/modules/tool-vscode/vscode.sh" --check 2>&1)"; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  VS Code extensions match curated allowlist (0 uncurated)%s\n' "$GREEN" "$RESET"
            record_check "workstation" "vscode-extensions" "pass" "0 uncurated extensions"
        elif grep -q "Uncurated extension" <<<"$vscode_check_out"; then
            [[ "$json_out" != "true" ]] && printf '  %s❌  Uncurated VS Code extension(s) installed (run: rigz tool vscode -x uncurated)%s\n' "$RED" "$RESET"
            record_check "workstation" "vscode-extensions" "fail" "Uncurated VS Code extensions installed" "rigz tool vscode -x uncurated"
            rc=1
        fi
    fi

    return "$rc"
}

audit_macos() {
    local rc=0
    [[ "$json_out" != "true" ]] && printf '%s==> [macOS Posture] Checking host security controls...%s\n' "$BOLD" "$RESET"

    if ! platform_is_macos; then
        local hl_val sl_val yama_val
        hl_val="$(sysctl -n fs.protected_hardlinks 2>/dev/null || echo "unknown")"
        sl_val="$(sysctl -n fs.protected_symlinks 2>/dev/null || echo "unknown")"
        yama_val="$(sysctl -n kernel.yama.ptrace_scope 2>/dev/null || echo "unknown")"
        if [[ "$hl_val" == "1" && "$sl_val" == "1" ]]; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  Kernel fs.protected_hardlinks/symlinks: 1/1%s\n' "$GREEN" "$RESET"
            record_check "macos" "kernel-fs-protect" "pass" "hardlinks=1, symlinks=1"
        else
            [[ "$json_out" != "true" ]] && printf '  %s⚠️   Kernel fs.protected_hardlinks=%s, symlinks=%s%s\n' "$YELLOW" "$hl_val" "$sl_val" "$RESET"
            record_check "macos" "kernel-fs-protect" "warn" "hardlinks=${hl_val}, symlinks=${sl_val}"
        fi
        if [[ "$yama_val" =~ ^[123]$ ]]; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  Yama ptrace_scope:    %s (restricted)%s\n' "$GREEN" "$yama_val" "$RESET"
            record_check "macos" "yama-ptrace" "pass" "ptrace_scope=${yama_val}"
        else
            [[ "$json_out" != "true" ]] && printf '  %sℹ️   Yama ptrace_scope:    %s%s\n' "$YELLOW" "$yama_val" "$RESET"
            record_check "macos" "yama-ptrace" "info" "ptrace_scope=${yama_val}"
        fi
        local sshd_state="disabled"
        local listeners=""
        if command -v ss &>/dev/null; then listeners="$(ss -tln 2>/dev/null || true)"; fi
        if grep -qE ':22[[:space:]]' <<<"$listeners"; then
            sshd_state="listening"
        elif command -v nc &>/dev/null && nc -z -w 1 127.0.0.1 22 &>/dev/null; then
            sshd_state="listening"
        fi
        if [[ "$sshd_state" == "listening" ]]; then
            [[ "$json_out" != "true" ]] && printf '  %s⚠️   Remote Login (sshd):  On (listening on :22; keep key-only auth or stop ssh.service)%s\n' "$YELLOW" "$RESET"
            record_check "macos" "remote-login" "warn" "On"
        else
            [[ "$json_out" != "true" ]] && printf '  %s✅  Remote Login (sshd):  Off%s\n' "$GREEN" "$RESET"
            record_check "macos" "remote-login" "pass" "Off"
        fi
        return 0
    fi

    if command -v fdesetup &>/dev/null; then
        local fv_status
        fv_status="$(fdesetup status 2>/dev/null || echo "unknown")"
        if [[ "$fv_status" == *"FileVault is On"* ]]; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  FileVault:            On%s\n' "$GREEN" "$RESET"
            record_check "macos" "filevault" "pass" "On"
        else
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  FileVault:            %s${RESET}\n" "$fv_status"
            record_check "macos" "filevault" "fail" "$fv_status"
            rc=1
        fi
    fi

    if command -v spctl &>/dev/null; then
        local gk_status
        gk_status="$(spctl --status 2>&1 || true)"
        if [[ "$gk_status" == *"assessments enabled"* ]]; then
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  Gatekeeper:           Enabled (%s)${RESET}\n" "$gk_status"
            record_check "macos" "gatekeeper" "pass" "$gk_status"
        else
            [[ "$json_out" != "true" ]] && printf "  ${YELLOW}⚠️   Gatekeeper:           %s${RESET}\n" "$gk_status"
            record_check "macos" "gatekeeper" "warn" "$gk_status"
        fi
    fi

    if command -v csrutil &>/dev/null; then
        local sip_status
        sip_status="$(csrutil status 2>/dev/null || echo "unknown")"
        if [[ "$sip_status" == *"enabled"* ]]; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  SIP:                  Enabled%s\n' "$GREEN" "$RESET"
            record_check "macos" "sip" "pass" "Enabled"
        else
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  SIP:                  %s${RESET}\n" "$sip_status"
            record_check "macos" "sip" "fail" "$sip_status"
            rc=1
        fi
    fi

    local fw_bin="/usr/libexec/ApplicationFirewall/socketfilterfw"
    if [[ -x "$fw_bin" ]]; then
        local fw_state
        fw_state="$("$fw_bin" --getglobalstate 2>/dev/null || echo "unknown")"
        if [[ "$fw_state" == *"enabled"* ]]; then
            [[ "$json_out" != "true" ]] && printf '  %s✅  Application Firewall: Enabled%s\n' "$GREEN" "$RESET"
            record_check "macos" "firewall" "pass" "Enabled"
        else
            [[ "$json_out" != "true" ]] && printf "  ${YELLOW}⚠️   Application Firewall: %s${RESET}\n" "$fw_state"
            record_check "macos" "firewall" "warn" "$fw_state"
        fi
    fi

    # 5. Remote Login (sshd). Off by default; warn when on, since exposure may be intentional.
    local sshd_state="unknown"
    if command -v launchctl &>/dev/null; then
        sshd_state="$(launchctl print-disabled system 2>/dev/null | sed -n 's/.*"com.openssh.sshd" => \(.*\)/\1/p' | tr -d ' ;')"
        [[ -z "$sshd_state" ]] && sshd_state="unknown"
    fi
    if [[ "$sshd_state" == "unknown" ]] && command -v nc &>/dev/null; then
        if nc -z -w 1 127.0.0.1 22 &>/dev/null; then sshd_state="listening"; else sshd_state="disabled"; fi
    fi
    case "$sshd_state" in
        disabled)
            [[ "$json_out" != "true" ]] && printf '  %s✅  Remote Login (sshd):  Off%s\n' "$GREEN" "$RESET"
            record_check "macos" "remote-login" "pass" "Off"
            ;;
        enabled|listening)
            [[ "$json_out" != "true" ]] && printf '  %s⚠️   Remote Login (sshd):  On (disable: System Settings > General > Sharing, or keep key-only auth)%s\n' "$YELLOW" "$RESET"
            record_check "macos" "remote-login" "warn" "On"
            ;;
        *)
            [[ "$json_out" != "true" ]] && printf '  %sℹ️   Remote Login (sshd):  state unknown%s\n' "$YELLOW" "$RESET"
            record_check "macos" "remote-login" "info" "unknown"
            ;;
    esac

    return "$rc"
}

check_pem_has_emudhra_root() {
    local pem_file="$1"
    [[ -f "$pem_file" ]] || return 1
    # Match base64 body lines from emSign ECC Root CA - G3 and emSign Root TLS CA - G3 (roots.json)
    grep -qE 'b2dpZXMgTGltaXRlZDEgMB4GA1UEAxMXZW1TaWduIEVDQyBSb290IENBIC0gRzMw|VExTIENBIC0gRzMwdjAQBgcqhkjOPQIBBgUrgQQAIgNiAARfD9w/q1cWxL6D9bMG' "$pem_file" 2>/dev/null
}

audit_tls() {
    local rc=0
    [[ "$json_out" != "true" ]] && printf '%s==> [TLS & CA Trust] Auditing TLS verification settings and CA trust stores...%s\n' "$BOLD" "$RESET"

    # 1. Environment variables & config files that disable TLS certificate verification
    local bypass_hits=()
    [[ "${NODE_TLS_REJECT_UNAUTHORIZED:-}" == "0" ]] && bypass_hits+=("env:NODE_TLS_REJECT_UNAUTHORIZED=0")
    [[ "${PYTHONHTTPSVERIFY:-}" == "0" ]] && bypass_hits+=("env:PYTHONHTTPSVERIFY=0")
    [[ "${GIT_SSL_NO_VERIFY:-}" =~ ^(1|true|TRUE|yes)$ ]] && bypass_hits+=("env:GIT_SSL_NO_VERIFY=${GIT_SSL_NO_VERIFY}")

    local sf
    for sf in "$HOME/.zshrc" "$HOME/.zshenv" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/projects/.envrc"; do
        [[ -f "$sf" ]] || continue
        if grep -qE '^[[:space:]]*(export[[:space:]]+)?(NODE_TLS_REJECT_UNAUTHORIZED=0|PYTHONHTTPSVERIFY=0|GIT_SSL_NO_VERIFY=(1|true))' "$sf" 2>/dev/null; then
            bypass_hits+=("${sf/#$HOME/\~}:tls-bypass-export")
        fi
    done

    if [[ -f "$HOME/.curlrc" ]] && grep -qE '^[[:space:]]*(-k|--insecure|insecure)([[:space:]]|$)' "$HOME/.curlrc" 2>/dev/null; then
        # shellcheck disable=SC2088  # a label for the report, not a path
        bypass_hits+=("~/.curlrc:insecure")
    fi
    for nf in "$HOME/.npmrc" "$HOME/projects/.npmrc"; do
        if [[ -f "$nf" ]] && grep -qiE '^[[:space:]]*strict-ssl[[:space:]]*=[[:space:]]*false' "$nf" 2>/dev/null; then
            bypass_hits+=("${nf/#$HOME/\~}:strict-ssl=false")
        fi
    done
    if [[ -f "$HOME/.gitconfig" ]] && grep -qiE '^[[:space:]]*sslverify[[:space:]]*=[[:space:]]*false' "$HOME/.gitconfig" 2>/dev/null; then
        # shellcheck disable=SC2088  # a label for the report, not a path
        bypass_hits+=("~/.gitconfig:http.sslVerify=false")
    fi
    local pc
    for pc in "${XDG_CONFIG_HOME:-$HOME/.config}/pip/pip.conf" "$HOME/Library/Application Support/pip/pip.conf" "$HOME/.pip/pip.conf"; do
        if [[ -f "$pc" ]] && grep -qiE '^[[:space:]]*trusted-host[[:space:]]*=' "$pc" 2>/dev/null; then
            bypass_hits+=("${pc/#$HOME/\~}:trusted-host")
        fi
    done

    if [[ ${#bypass_hits[@]} -gt 0 ]]; then
        local joined_bypasses
        joined_bypasses="$(IFS=', '; echo "${bypass_hits[*]}")"
        [[ "$json_out" != "true" ]] && printf "  ${RED}❌  TLS verification disabled: %s${RESET}\n" "$joined_bypasses"
        record_check "tls" "tls-verify-bypass" "fail" "$joined_bypasses" "Remove TLS verification bypass flags from environment/dotfiles"
        rc=1
    else
        [[ "$json_out" != "true" ]] && printf '  %s✅  No TLS verification bypasses in env or dotfiles (.npmrc/.gitconfig/.curlrc/pip.conf)%s\n' "$GREEN" "$RESET"
        record_check "tls" "tls-verify-bypass" "pass" "TLS verification enforced"
    fi

    # 2. Custom CA bundle overrides (env vars & git/npm cafile)
    local custom_vars=(SSL_CERT_FILE REQUESTS_CA_BUNDLE CURL_CA_BUNDLE NODE_EXTRA_CA_CERTS GIT_SSL_CAINFO PIP_CERT)
    local cv custom_found=0
    for cv in "${custom_vars[@]}"; do
        local cpath="${!cv:-}"
        [[ -z "$cpath" ]] && continue
        custom_found=1
        local expanded_path="${cpath/#\~/$HOME}"
        if [[ ! -f "$expanded_path" ]]; then
            [[ "$json_out" != "true" ]] && printf "  ${YELLOW}⚠️   Custom CA bundle %s=%s (file not found)${RESET}\n" "$cv" "$cpath"
            record_check "tls" "ca-env:${cv}" "warn" "${cpath} not found" "Unset ${cv} or point to a valid PEM bundle"
        elif check_pem_has_emudhra_root "$expanded_path"; then
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  Custom CA bundle %s=%s contains compromised eMudhra G3 root${RESET}\n" "$cv" "$cpath"
            record_check "tls" "ca-env:${cv}" "fail" "${cpath} contains compromised eMudhra G3 root" "Update CA bundle or unset ${cv}"
            rc=1
        else
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  Custom CA bundle %s=%s is clean${RESET}\n" "$cv" "$cpath"
            record_check "tls" "ca-env:${cv}" "pass" "${cpath} clean"
        fi
    done
    if [[ "$custom_found" -eq 0 ]]; then
        record_check "tls" "ca-env" "pass" "No custom CA bundle environment overrides set"
    fi

    # 3. System & Homebrew CA bundles + Python certifi check
    local default_sys_pem="/etc/ssl/certs/ca-certificates.crt"
    [[ ! -f "$default_sys_pem" ]] && default_sys_pem="/etc/ssl/cert.pem"
    local sys_pem="${RIGZ_SYS_CERT_PEM:-$default_sys_pem}"
    if [[ -f "$sys_pem" ]]; then
        if check_pem_has_emudhra_root "$sys_pem"; then
            [[ "$json_out" != "true" ]] && printf "  ${YELLOW}⚠️   System bundle %-26s still contains eMudhra G3 root${RESET}\n" "$sys_pem"
            record_check "tls" "ca-bundle:system" "warn" "${sys_pem} contains eMudhra G3 root" "rigz sec distrust"
        else
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  System bundle %-26s does not contain eMudhra G3 root${RESET}\n" "$sys_pem"
            record_check "tls" "ca-bundle:system" "pass" "${sys_pem} clean"
        fi
    fi

    local brew_pem=""
    for bp in "/home/linuxbrew/.linuxbrew/etc/ca-certificates/cert.pem" "/opt/homebrew/etc/ca-certificates/cert.pem" "/usr/local/etc/ca-certificates/cert.pem"; do
        [[ -f "$bp" ]] && { brew_pem="$bp"; break; }
    done
    if [[ -n "$brew_pem" ]]; then
        if check_pem_has_emudhra_root "$brew_pem"; then
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  Homebrew CA bundle %-21s contains compromised eMudhra G3 root (run: brew upgrade ca-certificates)${RESET}\n" "$brew_pem"
            record_check "tls" "ca-bundle:homebrew" "fail" "${brew_pem} contains compromised eMudhra G3 root" "brew upgrade ca-certificates"
            rc=1
        else
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  Homebrew CA bundle %-21s does not contain eMudhra G3 root${RESET}\n" "$brew_pem"
            record_check "tls" "ca-bundle:homebrew" "pass" "${brew_pem} clean"
        fi
    fi

    if command -v python3 &>/dev/null; then
        local certifi_info
        certifi_info="$(python3 -c 'import certifi; print(getattr(certifi, "__version__", "unknown") + "|" + certifi.where())' 2>/dev/null || true)"
        if [[ -n "$certifi_info" ]]; then
            local certifi_ver="${certifi_info%%|*}"
            local certifi_pem="${certifi_info#*|}"
            [[ "$certifi_pem" == "/etc/ssl/certs/ca-certificates.crt" ]] && certifi_pem="$sys_pem"
            if check_pem_has_emudhra_root "$certifi_pem"; then
                [[ "$json_out" != "true" ]] && printf "  ${RED}❌  python3 certifi (%s) bundle contains compromised eMudhra G3 root${RESET}\n" "$certifi_ver"
                record_check "tls" "ca-bundle:certifi" "fail" "certifi ${certifi_ver} (${certifi_pem}) contains eMudhra G3 root" "python3 -m pip install -U 'certifi>=2026.10.19'"
                rc=1
            else
                [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  python3 certifi (%s) bundle does not contain eMudhra G3 root${RESET}\n" "$certifi_ver"
                record_check "tls" "ca-bundle:certifi" "pass" "certifi ${certifi_ver} clean"
            fi
        fi
    fi

    # pip verifies against its vendored certifi copy, not the certifi package above,
    # unless PIP_CERT points elsewhere. Check Apple's python3 and the one on PATH.
    local pip_pythons=() py seen_pip=""
    if [[ -n "${RIGZ_PIP_PYTHONS+x}" ]]; then
        read -r -a pip_pythons <<<"$RIGZ_PIP_PYTHONS"
    else
        command -v python3 &>/dev/null && pip_pythons+=("$(command -v python3)")
        # The /usr/bin/python3 shim pops an install dialog without the Command Line Tools.
        [[ -x /usr/bin/python3 ]] && xcode-select -p &>/dev/null && pip_pythons+=("/usr/bin/python3")
    fi
    for py in "${pip_pythons[@]}"; do
        local pip_info pip_ver pip_pem pip_cert
        pip_info="$("$py" -c 'import os, pip; from pip._vendor import certifi; print(pip.__version__ + "|" + certifi.where() + "|" + os.environ.get("PIP_CERT", ""))' 2>/dev/null || true)"
        [[ -n "$pip_info" ]] || continue
        IFS='|' read -r pip_ver pip_pem pip_cert <<<"$pip_info"
        [[ "|$seen_pip|" == *"|$pip_pem|"* ]] && continue
        seen_pip="${seen_pip}|${pip_pem}"
        local pip_check="ca-bundle:pip:${py}"
        if [[ -n "$pip_cert" ]] && ! check_pem_has_emudhra_root "$pip_cert"; then
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  pip %s (%s) uses PIP_CERT=%s without eMudhra G3 root${RESET}\n" "$pip_ver" "$py" "$pip_cert"
            record_check "tls" "$pip_check" "pass" "pip ${pip_ver} PIP_CERT=${pip_cert} clean"
        elif check_pem_has_emudhra_root "${pip_cert:-$pip_pem}"; then
            local pip_fix="${py} -m pip install -U 'pip>=26.2.2'"
            if [[ "$py" == "/usr/bin/python3" ]]; then
                pip_fix="rigz sec distrust (points Apple pip at /etc/ssl/cert.pem via PIP_CERT)"
                [[ "$pip_pem" == /Library/Developer/CommandLineTools/* ]] || pip_fix="export PIP_CERT=/etc/ssl/cert.pem in ~/.zshrc (Apple python3 is inside Xcode.app)"
            fi
            [[ "$json_out" != "true" ]] && printf "  ${RED}❌  pip %s (%s) vendored certifi contains compromised eMudhra G3 root (fix: %s)${RESET}\n" "$pip_ver" "$py" "$pip_fix"
            record_check "tls" "$pip_check" "fail" "pip ${pip_ver} (${pip_cert:-$pip_pem}) contains eMudhra G3 root" "$pip_fix"
            rc=1
        else
            [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  pip %s (%s) vendored certifi does not contain eMudhra G3 root${RESET}\n" "$pip_ver" "$py"
            record_check "tls" "$pip_check" "pass" "pip ${pip_ver} clean"
        fi
    done

    # 4. Live compromised CA distrust probe (eMudhra + Sectigo AAA cross-sign test hosts,
    # each with a CT-logged and a never-logged "noct" leaf).
    # Probe the PATH curl and the macOS system curl: they use different trust stores
    # (Homebrew/Anaconda curl read a CA bundle file; /usr/bin/curl uses macOS keychain trust settings).
    if [[ "${RIGZ_SKIP_LIVE_TLS:-0}" != "1" ]] && command -v curl &>/dev/null; then
        local probe_hosts=(
            "dv-g3b-emudhra.we-have-a-problem.com"
            "dv-g3b-aaa-emudhra.we-have-a-problem.com"
            "dv-g3b-noct-emudhra.we-have-a-problem.com"
            "dv-g3b-aaa-noct-emudhra.we-have-a-problem.com"
        )
        local path_curl probe_bins=() cb
        path_curl="$(command -v curl)"
        probe_bins+=("$path_curl")
        [[ -x /usr/bin/curl && "$path_curl" != "/usr/bin/curl" ]] && probe_bins+=("/usr/bin/curl")
        for cb in "${probe_bins[@]}"; do
            local label="Active curl" check_name="ca-probe:curl"
            if [[ "$cb" != "$path_curl" ]]; then
                label="System curl"
                platform_is_macos && label="macOS system curl"
                check_name="ca-probe:system-curl"
            fi
            local accepted=() rejected=0 unreachable=0 ph
            for ph in "${probe_hosts[@]}"; do
                case "$(tls_probe "$cb" "$ph" "Your client successfully connected")" in
                    accepted) accepted+=("$ph") ;;
                    rejected) rejected=$((rejected + 1)) ;;
                    *) unreachable=$((unreachable + 1)) ;;
                esac
            done

            if [[ ${#accepted[@]} -gt 0 ]]; then
                local acc_str
                acc_str="$(IFS=', '; echo "${accepted[*]}")"
                [[ "$json_out" != "true" ]] && printf "  ${RED}❌  %s (%s) ACCEPTED compromised eMudhra chain: %s${RESET}\n" "$label" "$cb" "$acc_str"
                if [[ "$check_name" == "ca-probe:system-curl" ]]; then
                    record_check "tls" "$check_name" "fail" "Trusted compromised chain(s): ${acc_str}" "rigz sec distrust (keychain deny + strip roots from /etc/ssl/cert.pem); re-run after macOS updates"
                else
                    record_check "tls" "$check_name" "fail" "Trusted compromised chain(s): ${acc_str}" "brew upgrade ca-certificates curl && install macOS updates"
                fi
                rc=1
            elif [[ "$rejected" -eq "${#probe_hosts[@]}" ]]; then
                [[ "$json_out" != "true" ]] && printf "  ${GREEN}✅  %s (%s) rejected all compromised eMudhra TLS test chains (${rejected}/${#probe_hosts[@]})${RESET}\n" "$label" "$cb"
                record_check "tls" "$check_name" "pass" "Rejected ${rejected}/${#probe_hosts[@]} compromised eMudhra chains"
            else
                [[ "$json_out" != "true" ]] && printf "  ${YELLOW}ℹ️   %s live CA probe inconclusive (offline or filtered network; ${rejected} rejected, ${unreachable} unreachable)${RESET}\n" "$label"
                record_check "tls" "$check_name" "info" "Offline/filtered (${rejected} rejected, ${unreachable} unreachable)"
            fi
        done
    fi

    return "$rc"
}

run_deps=false
run_git=false
run_workstation=false
run_tls=false
run_macos=false
run_install=false
do_fix=false
json_out=false
any_selected=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        -s|--scope)
            scope_val="${2:-}"
            case "$scope_val" in
                all)
                    run_deps=true; run_git=true; run_workstation=true; run_tls=true; run_macos=true ;;
                deps|actions)
                    run_deps=true ;;
                secrets|git)
                    run_git=true ;;
                perms|workstation)
                    run_workstation=true ;;
                tls)
                    run_tls=true ;;
                macos)
                    run_macos=true ;;
                *)
                    echo "❌ Unknown audit scope '$scope_val' (expected: all|deps|secrets|perms|tls|macos; aliases: git, workstation, actions)" >&2
                    exit 1 ;;
            esac
            any_selected=true
            shift 2
            ;;
        -a|--all)
            run_deps=true
            run_git=true
            run_workstation=true
            run_tls=true
            run_macos=true
            any_selected=true
            shift
            ;;
        -d|--deps)
            run_deps=true
            any_selected=true
            shift
            ;;
        -f|--fix)
            do_fix=true
            shift
            ;;
        -g|--secrets|--git)
            run_git=true
            any_selected=true
            shift
            ;;
        -w|--perms|--workstation)
            run_workstation=true
            any_selected=true
            shift
            ;;
        -t|--tls)
            run_tls=true
            any_selected=true
            shift
            ;;
        -m|--macos)
            run_macos=true
            any_selected=true
            shift
            ;;
        -i|--install)
            run_install=true
            any_selected=true
            shift
            ;;
        -j|--json)
            json_out=true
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

if [[ "$any_selected" == "false" ]]; then
    run_deps=true
    run_git=true
    run_workstation=true
    run_tls=true
    run_macos=true
fi

overall_rc=0

if [[ "$run_install" == "true" ]]; then
    install_audit_tools || overall_rc=$?
    [[ "$run_deps" == "false" && "$run_git" == "false" && "$run_workstation" == "false" && "$run_tls" == "false" && "$run_macos" == "false" ]] && exit "$overall_rc"
    [[ "$json_out" != "true" ]] && echo
fi

if [[ "$run_deps" == "true" ]]; then
    audit_deps "$do_fix" || overall_rc=$?
    [[ "$json_out" != "true" ]] && echo
fi

if [[ "$run_git" == "true" ]]; then
    audit_git_secrets || overall_rc=$?
    [[ "$json_out" != "true" ]] && echo
fi

if [[ "$run_workstation" == "true" ]]; then
    audit_workstation "$do_fix" || overall_rc=$?
    [[ "$json_out" != "true" ]] && echo
fi

if [[ "$run_tls" == "true" ]]; then
    audit_tls || overall_rc=$?
    [[ "$json_out" != "true" ]] && echo
fi

if [[ "$run_macos" == "true" ]]; then
    audit_macos || overall_rc=$?
    [[ "$json_out" != "true" ]] && echo
fi

if [[ "$json_out" == "true" ]]; then
    jq -n \
        --arg path "$CALLER_PWD" \
        --argjson ok "$([[ "$overall_rc" -eq 0 ]] && echo true || echo false)" \
        --argjson checks "$JSON_CHECKS" \
        '{
            ok: $ok,
            path: $path,
            summary: {
                total: ($checks | length),
                passed: ($checks | map(select(.status == "pass" or .status == "fixed")) | length),
                failed: ($checks | map(select(.status == "fail")) | length),
                warnings: ($checks | map(select(.status == "warn")) | length)
            },
            checks: $checks
        }'
    exit "$overall_rc"
fi

if [[ "$overall_rc" -eq 0 ]]; then
    echo "Security audit passed ✓"
else
    echo "Security audit reported issues ✗"
    exit "$overall_rc"
fi
