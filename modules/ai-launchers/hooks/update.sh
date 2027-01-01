#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
# shellcheck source=lib/pkgdiff.sh
source "$RIGZ_LIB/pkgdiff.sh"
trap 'report_cleanup' EXIT

# Homebrew ask mode is the default; never prompt during an unattended update.
export HOMEBREW_NO_ASK=1
# Hints and the list of new formulae add lines to every run without telling what was updated; a
# value of the user wins.
export HOMEBREW_NO_ENV_HINTS="${HOMEBREW_NO_ENV_HINTS:-1}"
export HOMEBREW_NO_UPDATE_REPORT_NEW="${HOMEBREW_NO_UPDATE_REPORT_NEW:-1}"

# The four agent CLIs. A CLI that Homebrew installed is upgraded as a cask; one that the vendor
# installed updates itself.
platform_is_linux && ensure_brew_in_path
report_section "rigz update ai-launchers"
brew_before="$(brew_versions)"

echo "==> Updating AI Coding Agent CLIs (Claude Code, OpenAI Codex, Google Antigravity, GitHub Copilot)..."
if command -v brew &>/dev/null && brew list --cask claude-code &>/dev/null; then
    upgrade_agent_cask "Claude Code" claude-code
elif command -v claude &>/dev/null; then
    echo "  → Updating Claude Code..."
    platform_is_linux && { ensure_claude_native_binary || true; }
    try_step "claude update" claude update
    platform_is_linux && { ensure_claude_native_binary || true; }
else
    hook_say "  ℹ️  Claude Code CLI not installed, skipping (run: {{run: rigz setup ai-launchers}})."
fi

# Antigravity CLI ships as the Homebrew cask 'antigravity-cli' (there is no npm package).
if command -v brew &>/dev/null && brew list --cask antigravity-cli &>/dev/null; then
    upgrade_agent_cask "Google Antigravity CLI" antigravity-cli
elif command -v agy &>/dev/null; then
    echo "  → Updating Google Antigravity CLI (agy update)..."
    try_step "agy update" agy update
else
    hook_say "  ℹ️  Antigravity CLI not installed, skipping (run: {{run: rigz setup ai-launchers}})."
fi

if command -v brew &>/dev/null && brew list --cask copilot-cli &>/dev/null; then
    upgrade_agent_cask "GitHub Copilot CLI" copilot-cli
elif command -v copilot &>/dev/null; then
    echo "  → Updating GitHub Copilot CLI (copilot update)..."
    try_step "copilot update" copilot update
else
    hook_say "  ℹ️  GitHub Copilot CLI not installed, skipping (run: {{run: rigz setup ai-launchers}})."
fi

if command -v brew &>/dev/null && brew list --cask codex &>/dev/null; then
    upgrade_agent_cask "OpenAI Codex CLI" codex
elif command -v npm &>/dev/null && command -v codex &>/dev/null; then
    echo "  → Updating OpenAI Codex CLI (@openai/codex)..."
    if platform_is_linux; then
        try_step "npm install -g @openai/codex" npm install -g --ignore-scripts @openai/codex@latest
    else
        try_step "npm install -g @openai/codex" npm install -g @openai/codex@latest
    fi
else
    hook_say "  ℹ️  OpenAI Codex CLI not installed, skipping (run: {{run: rigz setup ai-launchers}})."
fi
if command -v npm &>/dev/null && command -v gemini &>/dev/null; then
    echo "  → Removing retired Google Gemini CLI (@google/gemini-cli)..."
    npm uninstall -g --ignore-scripts @google/gemini-cli 2>/dev/null || true
fi

note_brew_upgrades "$brew_before" "$(brew_versions)"
report_hook_result "the agent CLIs are up to date"
