#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"

# The shims s-<agent> (the sandbox of the agent itself), sbx-<agent> (the microVM) and
# dc-<agent> (the dev container of the project) run
# `rigz ai <agent>`; none holds a path. A file of the same name that rigz did not write is kept
# and named, and the hook then fails.
shim_failed=0
if shell_shims_install; then
    echo "  ✅  Installed the sandboxed agent shims: $(shell_shim_dir)/{s-,sbx-,dc-}{claude,agy,antigravity,codex,copilot}"
else
    shim_failed=1
fi

# Retired: the shims of the Gemini CLI and the old project jumper, and the Gemini CLI itself.
rm -f "$HOME/.local/bin/s-gemini" "$HOME/.local/bin/sbx-gemini" "$HOME/.local/bin/pj"
if command -v gemini &>/dev/null && command -v npm &>/dev/null; then
    echo "  → Removing retired Google Gemini CLI (@google/gemini-cli)..."
    npm uninstall -g --ignore-scripts @google/gemini-cli 2>/dev/null || true
fi

# Retired: ~/.agy/settings.json (Gemini-era tools.sandbox, never read by agy). Its sandbox choice
# moves to the settings that the launcher reads.
legacy_agy_cfg="$HOME/.agy/settings.json"
if [[ -f "$legacy_agy_cfg" ]]; then
    legacy_sb="$(jq -r '.tools.sandbox // empty | tostring' "$legacy_agy_cfg" 2>/dev/null || true)"
    case "$legacy_sb" in
        sandbox-exec|true) "$BASH" "$RIGZ_MODULE_DIR/agy.sh" -S seatbelt ;;
        false) "$BASH" "$RIGZ_MODULE_DIR/agy.sh" -S none ;;
    esac
    rm -f "$legacy_agy_cfg"
    # shellcheck disable=SC2088
    echo "  ✅  Removed legacy ~/.agy/settings.json (sandbox default now in ~/.gemini/antigravity-cli/settings.json)"
fi
rmdir "$HOME/.agy/skills" "$HOME/.agy" 2>/dev/null || true

echo "==> Configuring Claude Code defaults..."
"$BASH" "$RIGZ_MODULE_DIR/claude-settings.sh"

if [[ "$shim_failed" -eq 1 ]]; then
    hook_exit failed "a shim was not written: a file of that name is not from rigz. Move or delete the file that is named above, then run setup again" "rigz setup ai-launchers"
fi
hook_exit ok "the fifteen shims and the Claude Code defaults are set"
