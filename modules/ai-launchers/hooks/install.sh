#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# The shims start these CLIs, so install any that is missing. Claude Code, Antigravity CLI and
# Copilot CLI are Homebrew casks on both systems (Antigravity has no npm package). Codex is a cask
# on Linux and an npm package on macOS.
platform_is_linux && ensure_brew_in_path

# RIGZ_SETUP_SKIP_INSTALLS=1 skips every install from the network (tests, a machine without one).
if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
    hook_exit ok "skipped: RIGZ_SETUP_SKIP_INSTALLS is set"
fi

export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
set +u
# shellcheck disable=SC1091
{ [[ -s "$NVM_DIR/nvm.sh" ]] && source "$NVM_DIR/nvm.sh"; } \
    || { [[ -s "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh" ]] && source "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh"; } \
    || { [[ -s "/opt/homebrew/opt/nvm/nvm.sh" ]] && source "/opt/homebrew/opt/nvm/nvm.sh"; } || true
set -u

missing=()
# have <bin>: the CLI is there. On Linux, the npm package of Claude Code can leave a stub that
# only prints a notice.
have() {
    command -v "$1" &>/dev/null || return 1
    if [[ "$1" == claude ]] && platform_is_linux && is_claude_postinstall_stub "$(command -v claude)"; then
        return 1
    fi
    return 0
}

ensure_cask_cli() {
    local bin="$1" cask="$2" npm_pkg="${3:-}"
    # On Linux an npm install of the same CLI moves to the cask: a native binary with a hash, and
    # no install script of npm.
    if platform_is_linux && [[ -n "$npm_pkg" ]] && command -v npm &>/dev/null && npm list -g --depth=0 "$npm_pkg" &>/dev/null && command -v brew &>/dev/null; then
        echo "  → Migrating $bin from npm ($npm_pkg) to Homebrew cask ($cask)..."
        npm uninstall -g --ignore-scripts "$npm_pkg" >/dev/null 2>&1 || true
        hash -r 2>/dev/null || true
    fi
    if have "$bin"; then
        printf "  ✅  %-8s (%s)\n" "$bin" "$(command -v "$bin")"
        return 0
    fi
    if command -v brew &>/dev/null; then
        echo "  → Installing $bin (Homebrew cask $cask)..."
        brew install --cask "$cask" || true
    elif platform_is_linux && [[ -n "$npm_pkg" ]] && command -v npm &>/dev/null; then
        echo "  → Installing $bin (npm $npm_pkg --ignore-scripts)..."
        npm install -g --ignore-scripts "$npm_pkg" || true
        [[ "$bin" == "claude" ]] && ensure_claude_native_binary || true
    fi
    hash -r 2>/dev/null || true
    if ! have "$bin"; then
        printf "  ⚠️   Could not install %s (run: brew install --cask %s)\n" "$bin" "$cask"
        missing+=("$bin")
    fi
}

echo "==> Ensuring AI agent CLIs (Claude Code, Antigravity CLI, GitHub Copilot CLI, OpenAI Codex)..."
ensure_cask_cli claude claude-code "@anthropic-ai/claude-code"
ensure_cask_cli agy antigravity-cli ""
ensure_cask_cli copilot copilot-cli "@github/copilot"
if platform_is_linux; then
    ensure_cask_cli codex codex "@openai/codex"
elif command -v codex &>/dev/null; then
    printf "  ✅  %-8s (%s)\n" "codex" "$(command -v codex)"
elif command -v npm &>/dev/null; then
    echo "  → Installing codex (npm @openai/codex)..."
    npm install -g @openai/codex@latest || true
    hash -r 2>/dev/null || true
    command -v codex &>/dev/null || missing+=(codex)
else
    echo "  ⚠️   codex missing and npm not found (run: rigz setup tool-node, then: rigz setup ai-launchers)"
    missing+=(codex)
fi

if [[ ${#missing[@]} -gt 0 ]]; then
    hook_exit failed "not installed: ${missing[*]}" "rigz setup ai-launchers"
fi
hook_exit ok "the four agent CLIs are installed"
