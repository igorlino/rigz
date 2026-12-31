#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The check of the module is the check of its command. A full folder or a full drive is a state
# that only a person can end: rigz deletes no file of a person, and no hook of this module can
# free the space. So the step waits for a person, and is no fault that rigz setup would repair.
rc=0
"$BASH" "$RIGZ_MODULE_DIR/tmp.sh" --check || rc=$?
case "$rc" in
    0) hook_exit ok "the temporary folders are in order" ;;
    1) hook_exit needs-person "a temporary folder or its drive is full, and only you can free the space" "rigz tool tmp -a" ;;
    *) hook_exit failed "the check of the temporary folders did not run (exit $rc)" "rigz tool tmp -c" ;;
esac
