#!/usr/bin/env bash
# A check of the banner fixture: the module is there when its mark is in the home folder of the run.
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

hook_run "git signs and connects through the 1Password agent" \
    "git or SSH is not set for the 1Password agent" "rigz setup tool-git" \
    test -e "$HOME/.banner-fixture/tool-git"
