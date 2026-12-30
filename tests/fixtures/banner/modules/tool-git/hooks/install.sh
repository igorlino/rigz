#!/usr/bin/env bash
# An install of the banner fixture: it writes the mark that the check looks for, and nothing else.
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

mkdir -p "$HOME/.banner-fixture"
hook_run "git signs and connects through the 1Password agent" \
    "the mark of the fixture cannot be written" "rigz setup tool-git" \
    touch "$HOME/.banner-fixture/tool-git"
