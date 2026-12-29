#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# nvm, and its lines in the startup file. On a new Linux machine nvm installs no Node.js by
# itself, so the LTS is installed when there is none.
"$BASH" "$RIGZ_MODULE_DIR/node.sh" --install >/dev/null 2>&1 || true
if platform_is_linux && [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]]; then
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
    set +u
    # shellcheck disable=SC1091
    { [[ -s "$NVM_DIR/nvm.sh" ]] && source "$NVM_DIR/nvm.sh"; } \
        || { [[ -s "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh" ]] && source "/home/linuxbrew/.linuxbrew/opt/nvm/nvm.sh"; } || true
    set -u
    if ! command -v node &>/dev/null; then
        echo "==> Installing Node.js LTS via nvm..."
        "$BASH" "$RIGZ_MODULE_DIR/node.sh" --lts \
            || hook_exit failed "Node.js LTS could not be installed" "rigz tool node -l"
        hook_exit changed "installed Node.js LTS"
    fi
fi
hook_exit ok "nvm is set up"
