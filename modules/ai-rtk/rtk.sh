#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

ROOT="$RIGZ_ROOT"
cd "$ROOT"

show_usage() {
    cat <<'EOF'
Usage: rigz ai rtk [OPTIONS]

Options:
  -i, --install             Install rtk via Homebrew (or official install script) if missing
  -S, --setup               Configure AI agent hooks (Claude Code, Codex, Antigravity, Copilot) via rtk init -g
  -d, --disable-telemetry   Ensure rtk telemetry is disabled (config.toml, env var, CLI)
  -s, --status              Show rtk version, telemetry status, and gain metrics
  -u, --uninstall           Remove RTK binary, agent hooks, telemetry config, and shell settings
  --help, -h                Show this help message

If no option is provided, all steps (install, disable telemetry, setup, and status check) will run.
EOF
}

install_rtk() {
    echo "==> Checking rtk installation..."
    if command -v rtk &>/dev/null; then
        printf "  ✅  rtk is already installed: %s\n" "$(rtk --version 2>&1 | head -1)"
    else
        if command -v brew &>/dev/null; then
            echo "  → Installing rtk via Homebrew..."
            brew install rtk
            printf "  ✅  Installed rtk: %s\n" "$(rtk --version 2>&1 | head -1)"
        else
            echo "  → Homebrew not found. Installing via official install script..."
            # The script and the release are pinned in data/downloads.json; the script checks the
            # archive against the checksums of that release.
            local installer
            installer="$(fetch_pinned rtk-install)"
            RTK_VERSION="$(pinned_version rtk-install)" sh "$installer"
            export PATH="$HOME/.local/bin:$PATH"
            if command -v rtk &>/dev/null; then
                printf "  ✅  Installed rtk: %s\n" "$(rtk --version 2>&1 | head -1)"
            else
                echo "  ❌  Failed to install rtk. Please install manually: https://github.com/rtk-ai/rtk" >&2
                exit 1
            fi
        fi
    fi
}

disable_telemetry() {
    echo "==> Ensuring rtk telemetry is disabled..."
    export RTK_TELEMETRY_DISABLED=1

    local config_dir="$HOME/.config/rtk"
    local config_file="$config_dir/config.toml"
    mkdir -p "$config_dir"
    if [[ -f "$config_file" ]]; then
        if grep -qF '[telemetry]' "$config_file"; then
            if ! grep -qF 'enabled = false' "$config_file"; then
                awk '
                    /\[telemetry\]/ { print; print "enabled = false"; next }
                    { print }
                ' "$config_file" > "$config_file.tmp" && mv "$config_file.tmp" "$config_file"
            fi
        else
            printf '\n[telemetry]\nenabled = false\n' >> "$config_file"
        fi
    else
        cat <<'EOF' > "$config_file"
[telemetry]
enabled = false
EOF
    fi
    printf "  ✅  Configured %s (telemetry.enabled = false)\n" "$config_file"

    if command -v rtk &>/dev/null; then
        rtk telemetry disable 2>/dev/null || true
        printf "  ✅  Ran 'rtk telemetry disable'\n"
    fi

    local zshrc="$HOME/.zshrc"
    local env_line='export RTK_TELEMETRY_DISABLED=1'
    if [[ -f "$zshrc" ]]; then
        if grep -qF 'RTK_TELEMETRY_DISABLED' "$zshrc"; then
            echo "  ✅  RTK_TELEMETRY_DISABLED already present in ~/.zshrc"
        else
            printf '\n# Disable RTK telemetry (managed by toolz)\n%s\n' "$env_line" >> "$zshrc"
            echo "  ✅  Added RTK_TELEMETRY_DISABLED=1 to ~/.zshrc"
        fi
    else
        printf '# Disable RTK telemetry (managed by toolz)\n%s\n' "$env_line" > "$zshrc"
        echo "  ✅  Created ~/.zshrc with RTK_TELEMETRY_DISABLED=1"
    fi
}

setup_rtk() {
    echo "==> Configuring rtk for AI agents..."
    if ! command -v rtk &>/dev/null; then
        echo "  ❌  rtk not found. Run with --install first." >&2
        exit 1
    fi

    export RTK_TELEMETRY_DISABLED=1

    local claude_profiles=()
    for dir in "$HOME"/.claude*; do
        if [[ -d "$dir" ]]; then
            claude_profiles+=("$dir")
        fi
    done

    if [[ ${#claude_profiles[@]} -eq 0 ]]; then
        claude_profiles=("$HOME/.claude")
    fi

    # rtk init prints a long report each time, even when nothing changed: show one line per agent,
    # and the full report only when it fails. --agent claude keeps a terminal from getting rtk's menu.
    local failed=0
    for profile in "${claude_profiles[@]}"; do
        CLAUDE_CONFIG_DIR="$profile" run_rtk_init "Claude Code ($(basename "$profile"))" rtk init -g --auto-patch --agent claude || failed=1
    done
    # rtk rejects --auto-patch with --codex ("--codex cannot be combined with --auto-patch")
    run_rtk_init "OpenAI Codex" rtk init -g --codex || failed=1
    run_rtk_init "Antigravity CLI" rtk init -g --auto-patch --agent antigravity || failed=1
    run_rtk_init "Copilot CLI" rtk init -g --copilot || failed=1

    # The retired Gemini CLI hook (~/.gemini/settings.json) is never read by Antigravity CLI
    if [[ -f "$HOME/.gemini/settings.json" ]] && grep -q "rtk-hook-gemini" "$HOME/.gemini/settings.json" 2>/dev/null; then
        echo "  → Removing legacy Gemini CLI hook..."
        rtk init -g --gemini --uninstall >/dev/null 2>&1 || true
    fi

    if [[ "$failed" -ne 0 ]]; then
        echo "  ❌  rtk hooks failed for an agent (see above; re-run: rigz ai rtk -S)" >&2
        return 1
    fi
    echo "  ℹ️  Restart running agents to load a changed hook."
}

# Runs `rtk init` ("$2...") for agent $1 and prints one line; prints rtk's own report when it fails.
run_rtk_init() {
    local label="$1" out rc=0
    shift
    out="$("$@" 2>&1)" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        printf "  ✅  %-26s hook configured\n" "$label"
    else
        printf "  ❌  %-26s rtk init failed (exit %s):\n" "$label" "$rc"
        printf '      %s\n' "${out//$'\n'/$'\n'      }"
    fi
    return "$rc"
}

show_hook_status() {
    local label="$1" file="$2" pattern="$3"
    # shellcheck disable=SC2088
    if [[ -e "$file" ]] && { [[ -z "$pattern" ]] || grep -q "$pattern" "$file" 2>/dev/null; }; then
        printf "  ✅  %-14s hook installed (%s)\n" "$label" "${file/#$HOME/\~}"
    else
        printf "  ❌  %-14s hook not installed (run: rigz ai rtk -S)\n" "$label"
    fi
}

show_status() {
    echo "==> RTK Status..."
    if ! command -v rtk &>/dev/null; then
        echo "  ❌  rtk is not installed."
        return
    fi
    printf "  Version:   %s\n" "$(rtk --version 2>&1 | head -1)"
    show_hook_status "Claude Code" "$HOME/.claude/settings.json" "rtk hook"
    show_hook_status "OpenAI Codex" "$HOME/.codex/hooks.json" "rtk"
    show_hook_status "Antigravity" "$HOME/.gemini/config/plugins/rtk" ""
    show_hook_status "Copilot CLI" "${COPILOT_HOME:-$HOME/.copilot}/hooks/rtk-rewrite.json" ""
    if [[ -f "$HOME/.gemini/settings.json" ]] && grep -q "rtk-hook-gemini" "$HOME/.gemini/settings.json" 2>/dev/null; then
        printf "  ⚠️  %-14s legacy hook in ~/.gemini/settings.json (run: rigz ai rtk -S)\n" "Gemini CLI"
    fi
    # RIGZ_RTK_BRIEF=1 (rigz update): hooks only, without the telemetry report and the savings table.
    [[ "${RIGZ_RTK_BRIEF:-0}" == 1 ]] && return 0
    echo "  Telemetry:"
    { rtk telemetry status 2>&1 || echo "disabled (RTK_TELEMETRY_DISABLED=1)"; } | grep -v '^[[:space:]]*Telemetry status:[[:space:]]*$' | sed 's/^/    /'
    echo
    echo "  → Savings summary (rtk gain):"
    rtk gain 2>&1 || true
}

uninstall_rtk() {
    echo "==> Uninstalling RTK and cleaning up agent integrations..."

    if command -v rtk &>/dev/null; then
        echo "  → Removing rtk hooks from Claude Code profiles..."
        local claude_profiles=()
        for dir in "$HOME"/.claude*; do
            if [[ -d "$dir" ]]; then
                claude_profiles+=("$dir")
            fi
        done
        [[ ${#claude_profiles[@]} -eq 0 ]] && claude_profiles=("$HOME/.claude")

        for profile in "${claude_profiles[@]}"; do
            local profile_name
            profile_name="$(basename "$profile")"
            echo "    • Removing hooks from Claude Code profile: $profile_name ($profile)..."
            CLAUDE_CONFIG_DIR="$profile" rtk init -g --uninstall 2>/dev/null || true
        done

        echo "  → Removing global agent hooks for OpenAI Codex..."
        rtk init -g --codex --uninstall 2>/dev/null || true

        echo "  → Removing global agent hooks for Antigravity CLI..."
        rtk init -g --agent antigravity --uninstall 2>/dev/null || true
        echo "  → Removing global agent hooks for GitHub Copilot CLI..."
        rtk init -g --copilot --uninstall 2>/dev/null || true
        rtk init -g --gemini --uninstall 2>/dev/null || true
    fi

    local zshrc="$HOME/.zshrc"
    if [[ -f "$zshrc" && -w "$zshrc" ]]; then
        if grep -qF 'RTK_TELEMETRY_DISABLED' "$zshrc"; then
            echo "  → Removing RTK telemetry settings from ~/.zshrc..."
            sed -i.bak '/# Disable RTK telemetry (managed by toolz)/d' "$zshrc" 2>/dev/null || true
            sed -i.bak '/export RTK_TELEMETRY_DISABLED=1/d' "$zshrc" 2>/dev/null || true
            rm -f "${zshrc}.bak"
            echo "  ✅  Cleaned ~/.zshrc"
        fi
    fi

    if [[ -d "$HOME/.config/rtk" ]]; then
        echo "  → Removing $HOME/.config/rtk..."
        rm -rf "$HOME/.config/rtk"
        echo "  ✅  Removed ~/.config/rtk"
    fi

    echo "  → Uninstalling rtk binary..."
    if command -v brew &>/dev/null && brew list rtk &>/dev/null; then
        echo "    • Uninstalling via Homebrew..."
        brew uninstall rtk
        echo "  ✅  Uninstalled rtk via Homebrew"
    elif [[ -f "$HOME/.local/bin/rtk" ]]; then
        echo "    • Removing $HOME/.local/bin/rtk..."
        rm -f "$HOME/.local/bin/rtk"
        echo "  ✅  Removed $HOME/.local/bin/rtk"
    elif [[ -f "/usr/local/bin/rtk" ]]; then
        echo "    • Removing /usr/local/bin/rtk..."
        rm -f "/usr/local/bin/rtk" 2>/dev/null || run_elevated rm -f "/usr/local/bin/rtk"
        echo "  ✅  Removed /usr/local/bin/rtk"
    else
        echo "  ℹ️  No managed rtk binary found to remove."
    fi

    echo "  ✅  RTK uninstall complete."
}

declare -a modes=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i)
            modes+=("install")
            shift
            ;;
        --setup|-S)
            modes+=("setup")
            shift
            ;;
        --disable-telemetry|-d)
            modes+=("telemetry")
            shift
            ;;
        --status|-s)
            modes+=("status")
            shift
            ;;
        --uninstall|-u)
            modes+=("uninstall")
            shift
            ;;
        --help|-h)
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

if [[ "${#modes[@]}" -eq 0 ]]; then
    modes=("all")
fi

for mode in "${modes[@]}"; do
    case "$mode" in
        install)
            install_rtk
            ;;
        setup)
            setup_rtk
            ;;
        telemetry)
            disable_telemetry
            ;;
        status)
            show_status
            ;;
        uninstall)
            uninstall_rtk
            ;;
        all)
            install_rtk
            echo
            disable_telemetry
            echo
            setup_rtk
            echo
            show_status
            ;;
    esac
done
