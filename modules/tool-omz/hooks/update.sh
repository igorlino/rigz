#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/report.sh
source "$RIGZ_LIB/report.sh"
trap 'report_cleanup' EXIT

# Oh My Zsh, the Powerlevel10k prompt and the custom plugins.
report_section "rigz update tool-omz"
echo "==> Updating Oh My Zsh, Powerlevel10k, and custom plugins..."
try_step "Oh My Zsh" "$BASH" "$RIGZ_MODULE_DIR/omz.sh" --update
report_hook_result "Oh My Zsh, the prompt and the plugins are up to date"
