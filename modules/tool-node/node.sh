#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-node/node.sh
# Manages Node.js LTS via nvm, Corepack (pnpm/yarn), and optional .npmrc security hygiene.

ROOT="$RIGZ_ROOT"
cd "$ROOT"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/pkg-credentials.sh
source "$RIGZ_LIB/pkg-credentials.sh"
ensure_brew_in_path

show_usage() {
    cat <<'EOF'
Usage: rigz tool node [OPTIONS]

Options:
  -c, --check           Verify nvm, Node.js LTS, Corepack, and .npmrc hygiene (default)
  -i, --install         Install nvm via Homebrew, create ~/.nvm, and configure ~/.zshrc
  -l, --lts             Install and activate latest Node.js LTS version via nvm
  -V, --version <ver>   Install and activate a specific Node.js version via nvm (e.g. 20, 22, lts/*)
  -L, --list            List installed Node.js versions and aliases via nvm
  -p, --corepack        Enable Corepack (for pnpm and yarn) on the active Node.js installation
  -r, --registry        Write the registry and credential files for Node that a module of an
                        overlay brings (a private registry); without such a module there is
                        nothing to write
  -n, --dry-run         With -r: print what would be written
  -h, --help            Show this help message

Flags -i, -l, -V, and -p can be combined (e.g. rigz tool node -i -l -p).
Without options, runs --check.
EOF
}

bootstrap_nvm_zshrc() {
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    mkdir -p "$NVM_DIR"
    local brew_nvm=""
    if [[ -d "/home/linuxbrew/.linuxbrew/opt/nvm" ]]; then
        brew_nvm="/home/linuxbrew/.linuxbrew/opt/nvm"
    elif [[ -d "$HOME/.linuxbrew/opt/nvm" ]]; then
        brew_nvm="$HOME/.linuxbrew/opt/nvm"
    elif [[ -d "/opt/homebrew/opt/nvm" ]]; then
        brew_nvm="/opt/homebrew/opt/nvm"
    elif [[ -d "/usr/local/opt/nvm" ]]; then
        brew_nvm="/usr/local/opt/nvm"
    elif command -v brew &>/dev/null; then
        brew_nvm="$(brew --prefix nvm 2>/dev/null || true)"
    fi

    if [[ -n "$brew_nvm" && -d "$brew_nvm" ]]; then
        [[ ! -e "$NVM_DIR/nvm.sh" && -f "$brew_nvm/libexec/nvm.sh" ]] && ln -s "$brew_nvm/libexec/nvm.sh" "$NVM_DIR/nvm.sh"
        [[ ! -e "$NVM_DIR/nvm-exec" && -f "$brew_nvm/libexec/nvm-exec" ]] && ln -s "$brew_nvm/libexec/nvm-exec" "$NVM_DIR/nvm-exec"
    fi

    local zshrc="$HOME/.zshrc"
    touch "$zshrc"
    if ! grep -q 'NVM_DIR' "$zshrc" 2>/dev/null; then
        cat >> "$zshrc" <<'EOF'

# nvm - Node Version Manager
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh" ] && \. "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh"
[ -s "/home/linuxbrew/.linuxbrew/opt/nvm/etc/bash_completion.d/nvm" ] && \. "/home/linuxbrew/.linuxbrew/opt/nvm/etc/bash_completion.d/nvm"
[ -s "/opt/homebrew/opt/nvm/nvm.sh" ] && \. "/opt/homebrew/opt/nvm/nvm.sh"
[ -s "/opt/homebrew/opt/nvm/etc/bash_completion.d/nvm" ] && \. "/opt/homebrew/opt/nvm/etc/bash_completion.d/nvm"
EOF
        echo "  ✅  Added NVM_DIR and nvm.sh loader to ~/.zshrc"
    else
        echo "  ✅  NVM_DIR already configured in ~/.zshrc"
    fi
}

install_nvm() {
    echo "==> Installing and configuring nvm (Node Version Manager)..."
    if ! load_nvm; then
        if ! command -v brew &>/dev/null; then
            echo "  ❌  Homebrew not found. Install Homebrew first: https://brew.sh/" >&2
            return 1
        fi
        echo "  → Installing nvm via Homebrew..."
        brew install nvm
    fi
    bootstrap_nvm_zshrc
    if load_nvm; then
        set +u
        printf "  ✅  nvm ready (v%s) in %s\n" "$(nvm --version 2>/dev/null || echo "unknown")" "$NVM_DIR"
        set -u
    else
        echo "  ❌  Failed to load nvm after installation" >&2
        return 1
    fi
}

load_nvm() {
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    if [[ -s "$NVM_DIR/nvm.sh" ]]; then
        set +u
        # shellcheck disable=SC1091
        source "$NVM_DIR/nvm.sh"
        set -u
        return 0
    elif [[ -s "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh" ]]; then
        set +u
        # shellcheck disable=SC1091
        source "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh"
        set -u
        return 0
    elif [[ -s "$HOME/.linuxbrew/opt/nvm/nvm.sh" ]]; then
        set +u
        # shellcheck disable=SC1091
        source "$HOME/.linuxbrew/opt/nvm/nvm.sh"
        set -u
        return 0
    elif [[ -s "/opt/homebrew/opt/nvm/nvm.sh" ]]; then
        set +u
        # shellcheck disable=SC1091
        source "/opt/homebrew/opt/nvm/nvm.sh"
        set -u
        return 0
    elif [[ -s "/usr/local/opt/nvm/nvm.sh" ]]; then
        set +u
        # shellcheck disable=SC1091
        source "/usr/local/opt/nvm/nvm.sh"
        set -u
        return 0
    fi
    return 1
}

check_node_lts() {
    local ok=1
    echo "==> Checking Node.js & nvm..."
    if ! load_nvm; then
        echo "  ❌  nvm not found (checked \$NVM_DIR/nvm.sh and Homebrew nvm paths) — run: brew install nvm"
        return 1
    fi

    set +u
    local nvm_ver current_ver shell_ver installed_lts remote_lts
    nvm_ver="$(nvm --version 2>/dev/null || echo "unknown")"
    # Judge the nvm default (what new shells get), not this process's PATH: an inherited
    # PATH from an older shell would otherwise report a stale "active" version.
    shell_ver="$(nvm current 2>/dev/null || echo "none")"
    # nvm prints "N/A" and exits non-zero for an alias it cannot resolve: assign the fallback
    # instead of appending it with `|| echo`, which would join both into "N/A<newline>none".
    current_ver="$(nvm version default 2>/dev/null)" || current_ver=""
    [[ "$current_ver" == "N/A" || -z "$current_ver" ]] && current_ver="$shell_ver"
    installed_lts="$(nvm version 'lts/*' 2>/dev/null)" || installed_lts="N/A"
    remote_lts="$(nvm version-remote --lts 2>/dev/null || echo "")"
    set -u

    printf "  ✅  nvm loaded (v%s)\n" "$nvm_ver"
    if [[ "$shell_ver" != "$current_ver" ]]; then
        printf "  ℹ️   This shell runs %s (inherited PATH); new shells use the nvm default %s\n" "$shell_ver" "$current_ver"
    fi

    # `nvm version 'lts/*'` is N/A when the newest LTS is not installed yet, even if an older LTS is:
    # only report "nothing installed" when there is no usable version at all.
    if [[ ( "$installed_lts" == "N/A" || -z "$installed_lts" ) && ( -z "$current_ver" || "$current_ver" == "none" || "$current_ver" == "system" || "$current_ver" == "N/A" ) ]]; then
        echo "  ❌  No Node.js LTS version installed via nvm — run: rigz tool node -l"
        return 1
    fi

    if [[ -n "$remote_lts" ]]; then
        if [[ "$current_ver" == "$remote_lts" ]]; then
            printf "  ✅  Node.js active version (%s) is at latest LTS\n" "$current_ver"
        elif [[ "$installed_lts" == "$remote_lts" ]]; then
            printf "  ⚠️   Latest LTS (%s) is installed, but active version is %s — run: rigz tool node -l\n" "$remote_lts" "$current_ver"
            ok=0
        else
            printf "  ❌  Node.js (%s) is behind latest remote LTS (%s) — run: rigz tool node -l\n" "$current_ver" "$remote_lts"
            ok=0
        fi
    else
        printf "  ℹ️   Could not query remote LTS (offline?); active=%s, local lts=%s\n" "$current_ver" "$installed_lts"
        if [[ "$current_ver" != "$installed_lts" ]]; then
            printf "  ⚠️   Active Node.js (%s) does not match local LTS (%s) — run: rigz tool node -l\n" "$current_ver" "$installed_lts"
            ok=0
        fi
    fi

    # Check optional .npmrc hygiene if present
    for npmrc_file in "$HOME/.npmrc" "$HOME/projects/.npmrc"; do
        [[ -f "$npmrc_file" ]] || continue
        local perm
        perm="$(file_perm_octal "$npmrc_file")"
        if [[ "$perm" == "600" || "$perm" == "400" ]]; then
            printf "  ✅  %s permissions are 0%s\n" "${npmrc_file/#$HOME/\~}" "$perm"
        else
            printf "  ❌  %s permissions are 0%s (expected 0600) — run: chmod 600 %s\n" "${npmrc_file/#$HOME/\~}" "$perm" "$npmrc_file"
            ok=0
        fi

        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
            if [[ "$line" =~ _authToken=([^[:space:]]+) ]]; then
                local val="${BASH_REMATCH[1]}"
                if [[ ! "$val" =~ ^\$\{[A-Za-z0-9_]+\}$ ]]; then
                    printf "  ❌  Hardcoded token found in %s (use \${NPM_TOKEN} env var instead)\n" "${npmrc_file/#$HOME/\~}"
                    ok=0
                fi
            fi
        done < "$npmrc_file"
    done

    # The files of a private registry, when a module brings them (pkg.credentials).
    if pkg_credentials_any node; then
        pkg_credentials_run check node || ok=0
    fi

    [[ "$ok" -eq 1 ]]
}

install_node_version() {
    local target_ver="$1"
    echo "==> Installing and activating Node.js ($target_ver) via nvm..."
    if ! load_nvm; then
        install_nvm || exit 1
    fi

    set +u
    local prev_ver
    prev_ver="$(nvm version default 2>/dev/null)" || prev_ver="N/A"
    # nvm install also switches to the version (installed or not): a following `nvm use` only repeats "Now using node".
    if [[ "$target_ver" == "lts" || "$target_ver" == "lts/*" ]]; then
        nvm install --lts
        nvm alias default 'lts/*'
    else
        nvm install "$target_ver"
        nvm alias default "$target_ver"
    fi
    local node_ver npm_ver
    node_ver="$(node --version 2>/dev/null || echo "unknown")"
    npm_ver="$(npm --version 2>/dev/null || echo "unknown")"

    # Global npm packages (e.g. @openai/codex) live per Node version: carry them over on a switch
    if [[ "$prev_ver" == v* && "$prev_ver" != "$node_ver" ]]; then
        echo "  → Reinstalling global npm packages from $prev_ver into $node_ver..."
        nvm reinstall-packages "$prev_ver" || echo "  ⚠️   Could not reinstall global packages from $prev_ver (run: nvm reinstall-packages $prev_ver)"
        ensure_claude_native_binary || true
    fi
    set -u

    printf "  ✅  Node.js active & default: %s (npm v%s)\n" "$node_ver" "$npm_ver"
}

list_node_versions() {
    echo "==> Installed Node.js versions (nvm):"
    if ! load_nvm; then
        echo "  ❌  nvm is not installed — run: rigz tool node -i" >&2
        return 1
    fi
    set +u
    nvm ls
    set -u
}

enable_corepack() {
    echo "==> Enabling Corepack (pnpm / yarn)..."
    load_nvm || true
    # Node.js 25+ no longer bundles Corepack; install it from npm on demand
    if ! command -v corepack &>/dev/null && command -v npm &>/dev/null; then
        echo "  → Corepack is not bundled with $(node --version 2>/dev/null || echo "this Node.js"); installing via npm..."
        npm install -g --ignore-scripts corepack || true
    fi
    if command -v corepack &>/dev/null; then
        corepack enable
        printf "  ✅  Corepack enabled (%s)\n" "$(corepack --version 2>/dev/null || echo "active")"
    else
        echo "  ⚠️   corepack binary not found on PATH (install via: npm install -g corepack)"
        return 1
    fi
}

do_check=0
do_install_nvm=0
do_lts=0
do_list=0
do_corepack=0
do_registry=0
target_version=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            do_check=1
            shift
            ;;
        -i|--install)
            do_install_nvm=1
            shift
            ;;
        -l|--lts)
            do_lts=1
            shift
            ;;
        -V|--version)
            target_version="${2:-}"
            if [[ -z "$target_version" ]]; then
                echo "❌ --version requires a Node.js version (e.g. 20, 22, lts/*)" >&2
                exit 2
            fi
            shift 2
            ;;
        -L|--list)
            do_list=1
            shift
            ;;
        -p|--corepack)
            do_corepack=1
            shift
            ;;
        -r|--registry)
            do_registry=1
            shift
            ;;
        -n|--dry-run)
            export RIGZ_DRY_RUN=1
            shift
            ;;
        -lp|-pl)
            do_lts=1
            do_corepack=1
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

if [[ "$do_check" -eq 0 && "$do_install_nvm" -eq 0 && "$do_lts" -eq 0 && -z "$target_version" && "$do_list" -eq 0 && "$do_corepack" -eq 0 && "$do_registry" -eq 0 ]]; then
    do_check=1
fi

rc=0
ran_step=0

if [[ "$do_install_nvm" -eq 1 ]]; then
    install_nvm || rc=1
    ran_step=1
fi

if [[ "$do_lts" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    install_node_version "lts/*" || rc=1
    ran_step=1
fi

if [[ -n "$target_version" ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    install_node_version "$target_version" || rc=1
    ran_step=1
fi

if [[ "$do_corepack" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    enable_corepack || rc=1
    ran_step=1
fi

if [[ "$do_list" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    list_node_versions || rc=1
    ran_step=1
fi

if [[ "$do_registry" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    if pkg_credentials_any node; then
        echo "==> Writing the registry and credential files for Node..."
        pkg_credentials_run write node || rc=$?
    else
        echo "  ℹ️   No module brings registry or credential files for Node: nothing to write."
    fi
    ran_step=1
fi

if [[ "$do_check" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    check_node_lts || rc=1
fi

exit "$rc"
