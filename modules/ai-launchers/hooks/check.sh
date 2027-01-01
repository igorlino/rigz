#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"

# The check of the launchers: the s-*, sbx-* and dc-* shims, the agent CLIs that they start, and the
# settings of each agent. A missing agent CLI is a note, because no machine needs all four.
platform_is_linux && ensure_brew_in_path

faults=0
fault() { faults=$((faults + 1)); }

echo "==> Checking the sandboxed agent shims..."
while IFS= read -r shim; do
    case "$(shell_shim_state "$shim")" in
        ok)
            printf "  ✅  %-24s (%s)\n" "$shim" "$(shell_shim_dir)/$shim"
            ;;
        missing)
            printf "  ❌  %-24s MISSING (run: rigz setup ai-launchers)\n" "$shim"
            fault
            ;;
        stale)
            printf "  ❌  %-24s out of date (run: rigz setup ai-launchers)\n" "$shim"
            fault
            ;;
        *)
            printf "  ❌  %-24s not written by rigz: move or delete %s, then run: rigz setup ai-launchers\n" "$shim" "$(shell_shim_dir)/$shim"
            fault
            ;;
    esac
done < <(shell_shim_names)

for deprecated_shim in s-gemini sbx-gemini pj; do
    # shellcheck disable=SC2088
    if [[ -e "$HOME/.local/bin/$deprecated_shim" ]]; then
        printf "  ⚠️  %-24s DEPRECATED (run: rigz setup ai-launchers to remove)\n" "~/.local/bin/$deprecated_shim"
        fault
    fi
done

echo
echo "==> Checking AI coding agent CLIs (Claude Code, Codex, Antigravity, Copilot)..."
missing_agents=0
for agent_cmd in claude codex agy copilot; do
    if command -v "$agent_cmd" &>/dev/null; then
        printf "  ✅  %-12s (%s)\n" "$agent_cmd" "$(command -v "$agent_cmd")"
    else
        printf "  ⚠️  %-12s not found in PATH (run: rigz setup ai-launchers)\n" "$agent_cmd"
        missing_agents=$((missing_agents + 1))
    fi
done
if command -v gemini &>/dev/null; then
    printf "  ⚠️  %-12s DEPRECATED (retired June 18, 2026; run: rigz setup ai-launchers to remove)\n" "gemini"
fi

# The check of each launcher informs: it reports the sandbox default and the settings of the agent.
# The microVM tier belongs to the sbx module, which has its own check.
agents=(agy copilot)
platform_is_linux && agents=(claude codex agy copilot)
for agent in "${agents[@]}"; do
    echo
    RIGZ_DOCTOR_SKIP_SBX=1 "$BASH" "$RIGZ_MODULE_DIR/$agent.sh" --check || true
done

if [[ "$faults" -gt 0 ]]; then
    hook_exit failed "$faults shims are missing, old or not written by rigz" "rigz doctor --fix ai-launchers"
fi
if [[ "$missing_agents" -gt 0 ]]; then
    hook_exit ok "the fifteen shims are in place; $missing_agents of the four agent CLIs are not installed ({{run: rigz doctor -v ai-launchers}})"
fi
hook_exit ok "the fifteen shims and the four agent CLIs are in place"
