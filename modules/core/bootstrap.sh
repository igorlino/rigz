#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# The bootstrap script is not in a module: it runs on a new machine, before rigz is installed.
# This command runs the same file, so that a dry run and a second run need no path.
exec /bin/bash "$RIGZ_ROOT/bootstrap/bootstrap.sh" "$@"
