#!/usr/bin/env bash
# A check of the banner fixture: the module is there when its mark is in the home folder of the run.
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

hook_run "nvm and Node.js LTS are there" \
    "nvm or Node.js is missing" "rigz setup tool-node" \
    test -e "$HOME/.banner-fixture/tool-node"
