#!/usr/bin/env bash
# A check of the banner fixture: the module is there when its mark is in the home folder of the run.
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

hook_run "zoxide and its shell hook are there" \
    "zoxide or its shell hook is missing" "rigz setup tool-zoxide" \
    test -e "$HOME/.banner-fixture/tool-zoxide"
