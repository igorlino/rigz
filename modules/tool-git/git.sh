#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# modules/tool-git/git.sh
# Repository status summary, global Git/SSH identity check, HTTPS-to-SSH remote conversion,
# last-N commit author repair, and running git commands with isolated configuration (no global/system config, no credential helper).

show_usage() {
    cat <<'EOF'
Usage: rigz tool git [OPTIONS] [COMMAND]

Commands:
  exec <git-args...>     Run git command with isolated config (no global/system config, no credential helper)
  clone <url> [args...]  Shorthand for 'exec clone' with isolated config

Options:
  -x, --exec <args...>   Run git command with isolated config
  -i, --info             Show git repository summary (default action)
  -c, --check            Check global Git identity (user.name, user.email), default branch, and SSH keys/agent
  -g, --setup-1password  Configure 1Password SSH Agent (~/.ssh/config IdentityAgent; on WSL core.sshCommand=ssh.exe), Git SSH commit signing (op-ssh-sign), and git defaults (init.defaultBranch=main, pull.rebase)
  -s, --convert-to-ssh   Convert git remote URL(s) from HTTPS to SSH
  -r, --remote <name>    Target remote name when converting (default: all HTTPS remotes)
  -a, --fix-author <n>   Rewrite the last <n> commits to the author/committer of the commit before them
  -h, --help             Show this help message

Without options, displays repository status summary (or global Git/SSH check if outside a repository).
EOF
}

run_isolated_git() {
    local args=("$@")
    local git_dir_args=()
    local subcmd=""
    local has_user_name=0
    local has_user_email=0
    local has_help=0

    local i=0
    while [[ $i -lt ${#args[@]} ]]; do
        local arg="${args[$i]}"
        case "$arg" in
            -C|--git-dir|--work-tree)
                if [[ $((i + 1)) -lt ${#args[@]} ]]; then
                    git_dir_args+=("$arg" "${args[$((i + 1))]}")
                    i=$((i + 2))
                    continue
                fi
                ;;
            -C*|--git-dir=*|--work-tree=*)
                git_dir_args+=("$arg")
                i=$((i + 1))
                continue
                ;;
            -c)
                if [[ $((i + 1)) -lt ${#args[@]} ]]; then
                    local cfg="${args[$((i + 1))]}"
                    [[ "$cfg" == user.name=* ]] && has_user_name=1
                    [[ "$cfg" == user.email=* ]] && has_user_email=1
                    i=$((i + 2))
                    continue
                fi
                ;;
            -c*)
                local cfg="${arg#-c}"
                [[ "$cfg" == user.name=* ]] && has_user_name=1
                [[ "$cfg" == user.email=* ]] && has_user_email=1
                i=$((i + 1))
                continue
                ;;
            --help|-h)
                has_help=1
                ;;
            -*)
                if [[ -z "$subcmd" ]]; then
                    i=$((i + 1))
                    continue
                fi
                ;;
            *)
                if [[ -z "$subcmd" ]]; then
                    subcmd="$arg"
                fi
                ;;
        esac
        i=$((i + 1))
    done

    local extra_cfg=()
    if [[ "$subcmd" == "commit" && "$has_help" -eq 0 && ( "$has_user_name" -eq 0 || "$has_user_email" -eq 0 ) ]]; then
        if [[ -z "${GIT_AUTHOR_NAME:-}" || -z "${GIT_AUTHOR_EMAIL:-}" ]]; then
            local last_name="" last_email=""
            last_name="$(git ${git_dir_args[@]+"${git_dir_args[@]}"} log -1 --format='%an' 2>/dev/null || true)"
            last_email="$(git ${git_dir_args[@]+"${git_dir_args[@]}"} log -1 --format='%ae' 2>/dev/null || true)"

            local local_name="" local_email=""
            local_name="$(git ${git_dir_args[@]+"${git_dir_args[@]}"} config --local --get user.name 2>/dev/null || true)"
            local_email="$(git ${git_dir_args[@]+"${git_dir_args[@]}"} config --local --get user.email 2>/dev/null || true)"

            local has_last=0 has_local=0
            [[ -n "$last_name" && -n "$last_email" ]] && has_last=1
            [[ -n "$local_name" && -n "$local_email" ]] && has_local=1

            local chosen_name="" chosen_email=""
            echo "Git identity required for isolated commit:" >&2
            if [[ "$has_last" -eq 1 ]]; then
                printf "  1) Reuse '%s <%s>' from last commit\n" "$last_name" "$last_email" >&2
            fi
            if [[ "$has_local" -eq 1 ]]; then
                printf "  2) Reuse '%s <%s>' from local\n" "$local_name" "$local_email" >&2
            fi
            echo "  3) Provide user and email" >&2

            local default_choice="3"
            if [[ "$has_last" -eq 1 ]]; then
                default_choice="1"
            elif [[ "$has_local" -eq 1 ]]; then
                default_choice="2"
            fi
            printf "Select option [%s]: " "$default_choice" >&2
            local choice=""
            if [[ -t 0 ]]; then
                read -r choice || true
            else
                read -t 1 -r choice || true
            fi
            choice="${choice:-$default_choice}"

            case "$choice" in
                1)
                    if [[ "$has_last" -eq 1 ]]; then
                        chosen_name="$last_name"
                        chosen_email="$last_email"
                    else
                        echo "❌ Error: Option 1 is not available (no commits in target repo)." >&2
                        exit 1
                    fi
                    ;;
                2)
                    if [[ "$has_local" -eq 1 ]]; then
                        chosen_name="$local_name"
                        chosen_email="$local_email"
                    else
                        echo "❌ Error: Option 2 is not available (no local git identity found)." >&2
                        exit 1
                    fi
                    ;;
                3)
                    while true; do
                        printf "User: " >&2
                        local eof_user=0
                        read -r chosen_name || eof_user=1
                        chosen_name="${chosen_name#"${chosen_name%%[![:space:]]*}"}"
                        chosen_name="${chosen_name%"${chosen_name##*[![:space:]]}"}"
                        if [[ -n "$chosen_name" && "$chosen_name" != *"<"* && "$chosen_name" != *">"* ]]; then
                            break
                        fi
                        echo "❌ Invalid user (must be non-empty and cannot contain '<' or '>')." >&2
                        [[ "$eof_user" -eq 1 ]] && exit 1
                    done

                    local email_regex='^[^[:space:]@<>]+@[^[:space:]@<>]+\.[^[:space:]@<>]+$'
                    while true; do
                        printf "Email: " >&2
                        local eof_email=0
                        read -r chosen_email || eof_email=1
                        chosen_email="${chosen_email#"${chosen_email%%[![:space:]]*}"}"
                        chosen_email="${chosen_email%"${chosen_email##*[![:space:]]}"}"
                        if [[ "$chosen_email" =~ $email_regex ]]; then
                            break
                        fi
                        echo "❌ Invalid email (expected name@domain.tld)." >&2
                        [[ "$eof_email" -eq 1 ]] && exit 1
                    done
                    ;;
                *)
                    echo "❌ Error: Invalid selection '$choice'." >&2
                    exit 1
                    ;;
            esac

            if [[ "$choice" != "2" && ( "$chosen_name" != "$local_name" || "$chosen_email" != "$local_email" ) ]]; then
                printf "Save '%s <%s>' to git config --local? [y/N]: " "$chosen_name" "$chosen_email" >&2
                local save_local=""
                if [[ -t 0 ]]; then
                    read -r save_local || true
                else
                    read -t 1 -r save_local || true
                fi
                if [[ "$save_local" =~ ^[Yy]([Ee][Ss])?$ ]]; then
                    git ${git_dir_args[@]+"${git_dir_args[@]}"} config --local user.name "$chosen_name"
                    git ${git_dir_args[@]+"${git_dir_args[@]}"} config --local user.email "$chosen_email"
                fi
            fi

            extra_cfg=(-c "user.name=$chosen_name" -c "user.email=$chosen_email")
        fi
    fi

    exec env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c credential.helper= ${extra_cfg[@]+"${extra_cfg[@]}"} "$@"
}

[[ "${1:-}" == "--" ]] && shift

if [[ $# -gt 0 ]]; then
    case "$1" in
        exec|run)
            shift
            [[ "${1:-}" == "--" ]] && shift
            if [[ $# -eq 0 ]]; then
                echo "❌ Error: Missing git command for exec (e.g. rigz tool git exec clone <url>)" >&2
                exit 1
            fi
            run_isolated_git "$@"
            ;;
        clone)
            shift
            [[ "${1:-}" == "--" ]] && shift
            if [[ $# -eq 0 ]]; then
                echo "❌ Error: Missing repository URL for clone (e.g. rigz tool git clone <url>)" >&2
                exit 1
            fi
            run_isolated_git clone "$@"
            ;;
        -x|--exec)
            shift
            [[ "${1:-}" == "--" ]] && shift
            if [[ $# -eq 0 ]]; then
                echo "❌ Error: Missing git command for -x/--exec (e.g. rigz tool git -x clone <url>)" >&2
                exit 1
            fi
            run_isolated_git "$@"
            ;;
    esac
fi

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RESET=$'\033[0m'
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    RED=$'\033[31m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
    CYAN=$'\033[36m'
else
    RESET=""
    BOLD=""
    DIM=""
    RED=""
    GREEN=""
    YELLOW=""
    CYAN=""
fi

check_git_identity() {
    local ok=1
    echo "==> Checking global Git configuration & SSH identity..."

    local user_name user_email def_branch pull_rebase gpg_sign gpg_ssh_prog
    user_name="$(git config --global --get user.name 2>/dev/null || true)"
    user_email="$(git config --global --get user.email 2>/dev/null || true)"
    def_branch="$(git config --global --get init.defaultBranch 2>/dev/null || true)"
    pull_rebase="$(git config --global --get pull.rebase 2>/dev/null || true)"
    gpg_sign="$(git config --global --get commit.gpgsign 2>/dev/null || true)"
    gpg_ssh_prog="$(git config --global --get gpg.ssh.program 2>/dev/null || true)"

    if [[ -n "$user_name" ]]; then
        printf "  ✅  git user.name:          %s\n" "$user_name"
    else
        echo "  ❌  git user.name is not set — run: git config --global user.name 'Your Name'"
        ok=0
    fi

    if [[ -n "$user_email" ]]; then
        printf "  ✅  git user.email:         %s\n" "$user_email"
    else
        echo "  ❌  git user.email is not set — run: git config --global user.email 'you@example.com'"
        ok=0
    fi

    if [[ -n "$def_branch" ]]; then
        printf "  ✅  init.defaultBranch:     %s\n" "$def_branch"
    else
        echo "  ℹ️   init.defaultBranch not set (recommended: rigz tool git -g)"
    fi

    [[ -n "$pull_rebase" ]] && printf "  ✅  pull.rebase:            %s\n" "$pull_rebase"
    [[ "$gpg_sign" == "true" ]] && printf "  ✅  commit.gpgsign:         true\n"
    [[ -n "$gpg_ssh_prog" ]] && printf "  ✅  gpg.ssh.program:        %s\n" "$gpg_ssh_prog"

    if uses_windows_ssh_agent; then
        if grep -qF "$OP_SSH_MARKER" "$HOME/.ssh/config" 2>/dev/null; then
            echo "  ❌  ~/.ssh/config:          IdentityAgent points at ~/.1password/agent.sock, which does not exist on WSL (run: rigz tool git -g)"
            ok=0
        elif [[ "$(git config --global --get core.sshCommand 2>/dev/null || true)" == ssh.exe ]]; then
            printf "  ✅  core.sshCommand:        ssh.exe (Windows OpenSSH -> 1Password SSH agent)\n"
        else
            echo "  ℹ️   core.sshCommand:        not ssh.exe; git over SSH cannot reach the Windows 1Password agent (run: rigz tool git -g)"
        fi
    elif [[ -f "$HOME/.ssh/config" ]] && grep -qE "2BUA8C4S2C\.com\.1password|\.1password/agent\.sock" "$HOME/.ssh/config" 2>/dev/null; then
        printf "  ✅  ~/.ssh/config:          1Password IdentityAgent configured\n"
    else
        echo "  ℹ️   ~/.ssh/config:          1Password IdentityAgent not configured (run: rigz tool git -g)"
    fi

    # Check SSH keys or 1Password SSH agent
    local op_sock="$HOME/.1password/agent.sock"
    [[ ! -S "$op_sock" ]] && op_sock="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
    local ssh_keys=()
    if [[ -d "$HOME/.ssh" ]]; then
        for kf in "$HOME"/.ssh/id_*.pub; do
            [[ -f "$kf" ]] && ssh_keys+=("$kf")
        done
    fi

    local win_agent_keys="" win_agent_rc=2
    if command -v ssh-add.exe &>/dev/null; then
        set +e
        win_agent_keys="$(timeout 2 ssh-add.exe -l </dev/null 2>/dev/null | tr -d '\r')"
        win_agent_rc=$?
        set -e
    fi

    if [[ -S "$op_sock" ]]; then
        printf "  ✅  1Password SSH Agent:    active (%s)\n" "${op_sock/#$HOME/\~}"
    elif [[ "$win_agent_rc" -eq 0 ]]; then
        printf "  ✅  1Password SSH Agent:    active (Windows SSH agent via ssh-add.exe)\n"
    elif [[ "$win_agent_rc" -eq 1 && "$win_agent_keys" == *"The agent has no identities"* ]]; then
        printf "  ✅  1Password SSH Agent:    active (Windows SSH agent running; 0 SSH keys stored in vault yet)\n"
    elif [[ ${#ssh_keys[@]} -gt 0 ]]; then
        printf "  ✅  SSH public key(s):      %d found in ~/.ssh\n" "${#ssh_keys[@]}"
    else
        echo "  ⚠️   No SSH public keys in ~/.ssh and 1Password SSH agent socket not detected"
    fi

    if ssh-add -l >/dev/null 2>&1; then
        local loaded_count
        loaded_count="$(ssh-add -l 2>/dev/null | wc -l | tr -d ' ')"
        printf "  ✅  SSH agent identities:   %s key(s) loaded\n" "$loaded_count"
    elif [[ "$win_agent_rc" -eq 0 && -n "$win_agent_keys" ]]; then
        local loaded_count
        loaded_count="$(printf '%s\n' "$win_agent_keys" | wc -l | tr -d ' ')"
        printf "  ✅  SSH agent identities:   %s key(s) loaded\n" "$loaded_count"
    fi

    [[ "$ok" -eq 1 ]]
}

OP_SSH_MARKER="# 1Password SSH Agent (managed by toolz / 2BUA8C4S2C.com.1password)"

# WSL without the Linux 1Password app: the agent lives on Windows, reachable only through ssh.exe.
uses_windows_ssh_agent() {
    [[ ! -S "$HOME/.1password/agent.sock" ]] || return 1
    platform_is_wsl || return 1
    command -v ssh.exe &>/dev/null
}

setup_1password_git_ssh() {
    echo "==> Configuring 1Password SSH Agent & Git defaults..."
    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    local ssh_cfg="$HOME/.ssh/config"
    touch "$ssh_cfg"
    chmod 600 "$ssh_cfg"

    # shellcheck disable=SC2088  # written to ~/.ssh/config as is; ssh expands the tilde
    local op_sock_rel="~/.1password/agent.sock"
    if platform_is_macos; then
        # shellcheck disable=SC2088  # the same: ssh expands the tilde
        op_sock_rel="~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
    fi
    if uses_windows_ssh_agent; then
        # The Windows 1Password app serves its agent to Windows OpenSSH only. ~/.1password/agent.sock
        # does not exist on WSL, and an IdentityAgent pointing at it breaks every ssh call.
        if grep -qF "$OP_SSH_MARKER" "$ssh_cfg" 2>/dev/null; then
            # Blank lines are held back so the one written before the block goes with it.
            awk -v marker="$OP_SSH_MARKER" '
                $0 == "" { blanks = blanks "\n"; next }
                $0 == marker { blanks = ""; skip = 2; next }
                skip > 0 && ($0 ~ /^Host \*$/ || $0 ~ /IdentityAgent .*1password/) { skip--; next }
                { skip = 0; printf "%s", blanks; blanks = ""; print }
                END { printf "%s", blanks }
            ' "$ssh_cfg" > "$ssh_cfg.tmp" && mv "$ssh_cfg.tmp" "$ssh_cfg"
            chmod 600 "$ssh_cfg"
            echo "  ✅  Removed the Linux 1Password IdentityAgent from ~/.ssh/config (not reachable on WSL)"
        fi
        git config --global core.sshCommand ssh.exe
        echo "  ✅  Set core.sshCommand=ssh.exe (Windows OpenSSH -> 1Password SSH agent)"
    elif ! grep -qE "2BUA8C4S2C\.com\.1password|\.1password/agent\.sock" "$ssh_cfg" 2>/dev/null; then
        cat >> "$ssh_cfg" <<EOF

$OP_SSH_MARKER
Host *
  IdentityAgent "$op_sock_rel"
EOF
        echo "  ✅  Configured 1Password IdentityAgent in ~/.ssh/config"
    else
        echo "  ✅  1Password IdentityAgent already present in ~/.ssh/config"
    fi

    git config --global init.defaultBranch main
    git config --global pull.rebase true
    git config --global gpg.format ssh
    local sign_prog=""
    if [[ -x "/opt/1Password/op-ssh-sign" ]]; then
        sign_prog="/opt/1Password/op-ssh-sign"
    elif [[ -x "/Applications/1Password.app/Contents/MacOS/op-ssh-sign" ]]; then
        sign_prog="/Applications/1Password.app/Contents/MacOS/op-ssh-sign"
    elif command -v op-ssh-sign-wsl.exe &>/dev/null; then
        sign_prog="$(command -v op-ssh-sign-wsl.exe)"
    else
        for candidate in \
            /mnt/c/Users/*/AppData/Local/Microsoft/WindowsApps/op-ssh-sign-wsl.exe \
            /mnt/c/Users/*/AppData/Local/1Password/app/8/op-ssh-sign-wsl.exe \
            /mnt/c/Users/*/AppData/Local/1Password/app/8/op-ssh-sign-wsl; do
            if [[ -f "$candidate" ]]; then
                sign_prog="$candidate"
                break
            fi
        done
    fi
    if [[ -n "$sign_prog" ]]; then
        git config --global gpg.ssh.program "$sign_prog"
        echo "  ✅  Configured gpg.ssh.program -> $sign_prog"
    fi
    echo "  ✅  Set global git defaults: init.defaultBranch=main, pull.rebase=true, gpg.format=ssh"
}

convert_url() {
    local url="$1"
    if [[ "$url" =~ ^https?://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)$ ]]; then
        local host="${BASH_REMATCH[2]}"
        local path="${BASH_REMATCH[4]}"
        path="${path%/}"
        [[ "$path" != *.git ]] && path="${path}.git"
        echo "git@${host}:${path}"
        return 0
    fi
    return 1
}

convert_to_ssh() {
    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
        echo "❌ Error: Not inside a git repository." >&2
        exit 1
    fi

    local target_remote="${1:-}"
    local remotes=()

    if [[ -n "$target_remote" ]]; then
        if ! git remote get-url "$target_remote" &>/dev/null; then
            echo "❌ Remote '${target_remote}' not found." >&2
            exit 1
        fi
        remotes=("$target_remote")
    else
        while IFS= read -r r; do
            [[ -n "$r" ]] && remotes+=("$r")
        done < <(git remote 2>/dev/null || true)
    fi

    if [[ ${#remotes[@]} -eq 0 ]]; then
        echo "❌ No git remotes configured in this repository." >&2
        exit 1
    fi

    local converted=0
    for r in "${remotes[@]}"; do
        local fetch_url push_url new_fetch_url new_push_url
        fetch_url="$(git remote get-url "$r" 2>/dev/null || echo "")"
        push_url="$(git remote get-url --push "$r" 2>/dev/null || echo "")"

        if new_fetch_url="$(convert_url "$fetch_url")"; then
            git remote set-url "$r" "$new_fetch_url"
            printf "  ✅  Converted remote '%s':\n      %s -> %s\n" "$r" "$fetch_url" "$new_fetch_url"
            converted=$((converted + 1))
        elif [[ "$fetch_url" =~ ^(git@|ssh://) ]]; then
            printf "  ℹ️   Remote '%s' is already using SSH: %s\n" "$r" "$fetch_url"
        else
            printf "  ⚠️   Remote '%s' is not an HTTPS URL: %s\n" "$r" "$fetch_url"
        fi

        if [[ "$push_url" != "$fetch_url" ]] && new_push_url="$(convert_url "$push_url")"; then
            git remote set-url --push "$r" "$new_push_url"
            printf "      Push URL updated: %s -> %s\n" "$push_url" "$new_push_url"
        fi
    done

    if [[ "$converted" -gt 0 ]]; then
        echo
        printf "Successfully converted %d remote(s) to SSH.\n" "$converted"
    fi
}

fix_author() {
    local count="$1"
    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
        echo "❌ Error: Not inside a git repository." >&2
        exit 1
    fi
    if [[ ! "$count" =~ ^[1-9][0-9]*$ ]]; then
        echo "❌ Error: -a/--fix-author needs a positive number of commits, got '${count}'." >&2
        exit 2
    fi
    if ! git rev-parse --verify --quiet "HEAD~${count}^{commit}" >/dev/null; then
        echo "❌ Error: No commit before the last ${count}; no previous identity to reuse." >&2
        exit 1
    fi
    if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
        echo "❌ Error: Working tree has uncommitted changes; commit or stash them first." >&2
        exit 1
    fi
    if [[ -n "$(git rev-list --merges "HEAD~${count}..HEAD")" ]]; then
        echo "❌ Error: Range contains merge commits; rewriting would flatten them." >&2
        exit 1
    fi

    local name email old_head
    name="$(git log -1 --format='%an' "HEAD~${count}")"
    email="$(git log -1 --format='%ae' "HEAD~${count}")"
    old_head="$(git rev-parse HEAD)"

    printf "==> Rewriting last %d commit(s) as '%s <%s>' (identity of %s)\n" \
        "$count" "$name" "$email" "$(git rev-parse --short "HEAD~${count}")"
    git log --format='  %h %an <%ae>  %s' "HEAD~${count}..HEAD"

    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    GIT_AUTHOR_NAME="$name" GIT_AUTHOR_EMAIL="$email" \
    GIT_COMMITTER_NAME="$name" GIT_COMMITTER_EMAIL="$email" \
    GIT_SEQUENCE_EDITOR=true \
        git -c credential.helper= rebase --quiet --empty=keep "HEAD~${count}" \
            --exec 'git commit --amend --no-edit --allow-empty --reset-author --quiet' || {
        git rebase --abort 2>/dev/null || true
        echo "❌ Error: Rewrite failed; repository restored to ${old_head:0:12}." >&2
        exit 1
    }

    echo "  ✅  Done. Previous HEAD: ${old_head:0:12} (recover with: git reset --hard ${old_head:0:12})"
    echo "  ℹ️   Rewritten commits are unsigned; if already pushed, a force-push is needed."
}

show_summary() {
    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
        check_git_identity
        return
    fi

    local repo_root repo_name git_dir prefix
    repo_root="$(git rev-parse --show-toplevel 2>/dev/null)"
    repo_name="$(basename "$repo_root")"
    git_dir="$(git rev-parse --git-dir 2>/dev/null)"
    prefix="$(git rev-parse --show-prefix 2>/dev/null || true)"

    local branch head_desc
    branch="$(git branch --show-current 2>/dev/null || true)"
    if [[ -n "$branch" ]]; then
        head_desc="${BOLD}${branch}${RESET}"
    else
        local short_sha
        short_sha="$(git rev-parse --short HEAD 2>/dev/null || echo "empty")"
        head_desc="${YELLOW}detached at ${short_sha}${RESET}"
    fi

    local tracking_info="" upstream
    upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
    if [[ -n "$upstream" ]]; then
        local ahead behind
        ahead="$(git rev-list --count "@{upstream}..HEAD" 2>/dev/null || echo 0)"
        behind="$(git rev-list --count "HEAD..@{upstream}" 2>/dev/null || echo 0)"
        if [[ "$ahead" -gt 0 && "$behind" -gt 0 ]]; then
            tracking_info="${YELLOW}ahead ${ahead}, behind ${behind}${RESET} vs ${upstream}"
        elif [[ "$ahead" -gt 0 ]]; then
            tracking_info="${CYAN}ahead ${ahead}${RESET} vs ${upstream}"
        elif [[ "$behind" -gt 0 ]]; then
            tracking_info="${YELLOW}behind ${behind}${RESET} vs ${upstream}"
        else
            tracking_info="${GREEN}up to date${RESET} with ${upstream}"
        fi
    else
        tracking_info="${DIM}no upstream configured${RESET}"
    fi

    local staged modified untracked conflicts status_summary
    staged="$(git diff --cached --numstat 2>/dev/null | wc -l | tr -d ' ')"
    modified="$(git diff --numstat 2>/dev/null | wc -l | tr -d ' ')"
    untracked="$(git ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' ')"
    conflicts="$(git diff --name-only --diff-filter=U 2>/dev/null | wc -l | tr -d ' ')"

    if [[ "$staged" -eq 0 && "$modified" -eq 0 && "$untracked" -eq 0 && "$conflicts" -eq 0 ]]; then
        status_summary="${GREEN}clean${RESET}"
    else
        local parts=()
        [[ "$conflicts" -gt 0 ]] && parts+=("${RED}${conflicts} conflicted${RESET}")
        [[ "$staged" -gt 0 ]]    && parts+=("${GREEN}${staged} staged${RESET}")
        [[ "$modified" -gt 0 ]]  && parts+=("${YELLOW}${modified} modified${RESET}")
        [[ "$untracked" -gt 0 ]] && parts+=("${DIM}${untracked} untracked${RESET}")
        printf -v status_summary "%s, " "${parts[@]}"
        status_summary="${status_summary%, }"
    fi

    local op_state=""
    if [[ -d "$git_dir/rebase-merge" || -d "$git_dir/rebase-apply" ]]; then
        op_state="${RED}⚠️  Rebase in progress${RESET}"
    elif [[ -f "$git_dir/MERGE_HEAD" ]]; then
        op_state="${RED}⚠️  Merge in progress${RESET}"
    elif [[ -f "$git_dir/CHERRY_PICK_HEAD" ]]; then
        op_state="${RED}⚠️  Cherry-pick in progress${RESET}"
    elif [[ -f "$git_dir/REVERT_HEAD" ]]; then
        op_state="${RED}⚠️  Revert in progress${RESET}"
    elif [[ -f "$git_dir/BISECT_LOG" ]]; then
        op_state="${YELLOW}⚠️  Bisect in progress${RESET}"
    fi

    local stash_count
    stash_count="$(git stash list 2>/dev/null | wc -l | tr -d ' ')"

    local last_commit
    last_commit="$(git log -1 --format="%h (%cr) %s [%an]" 2>/dev/null || echo "No commits yet")"

    if [[ -n "$prefix" ]]; then
        printf "${BOLD}Repository:${RESET} %s ${DIM}(%s, in %s)${RESET}\n" "$repo_name" "$repo_root" "${prefix%/}"
    else
        printf "${BOLD}Repository:${RESET} %s ${DIM}(%s)${RESET}\n" "$repo_name" "$repo_root"
    fi
    printf "${BOLD}Branch:${RESET}     %s (%s)\n" "$head_desc" "$tracking_info"
    printf "${BOLD}Status:${RESET}     %s\n" "$status_summary"
    [[ -n "$op_state" ]] && printf "${BOLD}Operation:${RESET}  %s\n" "$op_state"
    [[ "$stash_count" -gt 0 ]] && printf "${BOLD}Stashes:${RESET}    %d stash(es) saved\n" "$stash_count"
    printf "${BOLD}Commit:${RESET}     %s\n" "$last_commit"

    local remotes
    remotes="$(git remote 2>/dev/null || true)"
    if [[ -n "$remotes" ]]; then
        printf '%sRemotes:%s\n' "$BOLD" "$RESET"
        while IFS= read -r r; do
            local url
            url="$(git remote get-url "$r" 2>/dev/null || echo "unknown")"
            if [[ "$url" =~ ^https?:// ]]; then
                printf "  %-10s %s ${YELLOW}(https — run 'rigz tool git -s' to convert)${RESET}\n" "$r" "$url"
            elif [[ "$url" =~ ^(git@|ssh://) ]]; then
                printf "  %-10s %s ${GREEN}(ssh)${RESET}\n" "$r" "$url"
            else
                printf "  %-10s %s\n" "$r" "$url"
            fi
        done <<< "$remotes"
    else
        printf '%sRemotes:%s    %snone%s\n' "$BOLD" "$RESET" "$DIM" "$RESET"
    fi
}

mode="summary"
target_remote=""
fix_count=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --info|-i|--status)
            mode="summary"
            shift
            ;;
        --check|-c)
            mode="check"
            shift
            ;;
        --setup-1password|-g)
            mode="setup_op_ssh"
            shift
            ;;
        --convert-to-ssh|-s)
            mode="convert"
            shift
            ;;
        --fix-author|-a)
            if [[ $# -lt 2 ]]; then
                echo "❌ Missing argument for $1" >&2
                exit 1
            fi
            mode="fix_author"
            fix_count="$2"
            shift 2
            ;;
        --remote|-r)
            if [[ $# -lt 2 ]]; then
                echo "❌ Missing argument for $1" >&2
                exit 1
            fi
            target_remote="$2"
            shift 2
            ;;
        --help|-h)
            show_usage
            exit 0
            ;;
        *)
            if [[ "$mode" == "convert" && -z "$target_remote" && "$1" != -* ]]; then
                target_remote="$1"
                shift
            else
                echo "❌ Unknown argument: $1" >&2
                show_usage >&2
                exit 2
            fi
            ;;
    esac
done

case "$mode" in
    check)
        check_git_identity
        ;;
    setup_op_ssh)
        setup_1password_git_ssh
        ;;
    convert)
        convert_to_ssh "$target_remote"
        ;;
    fix_author)
        fix_author "$fix_count"
        ;;
    summary)
        show_summary
        ;;
esac
