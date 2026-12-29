#!/usr/bin/env bash
# Entrypoint for the ai-sandbox kit: waits for the lifecycle startup env and execs the selected agent.
set -euo pipefail

for _ in $(seq 1 50); do
    # shellcheck disable=SC1091
    [ -s /etc/sandbox-persistent.sh ] && . /etc/sandbox-persistent.sh
    [ -n "${SBX_AGENT:-}" ] && break
    sleep 0.1
done
export SBX_AGENT="${SBX_AGENT:-agy}"
export RTK_TELEMETRY_DISABLED=1

case "$SBX_AGENT" in
    claude|codex|agy|copilot) ;;
    antigravity) SBX_AGENT="agy" ;;
    *) echo "Unsupported SBX_AGENT: $SBX_AGENT (expected: claude, codex, agy, copilot)" >&2; exit 1 ;;
esac

# Antigravity uses a Gemini API key only with "modelProvider": "gemini" in settings.json, and
# refuses to start when that is set without GEMINI_API_KEY. Follow the key the host-auth mixin
# injects; without it agy shows its Google sign-in.
if [[ "$SBX_AGENT" == "agy" ]]; then
    agy_settings="$HOME/.gemini/antigravity-cli/settings.json"
    mkdir -p "$(dirname "$agy_settings")"
    [[ -s "$agy_settings" ]] || echo '{}' > "$agy_settings"
    if [[ -n "${GEMINI_API_KEY:-}" ]]; then
        jq '.modelProvider = "gemini"' "$agy_settings" > "$agy_settings.tmp"
    else
        jq 'del(.modelProvider)' "$agy_settings" > "$agy_settings.tmp"
    fi
    mv "$agy_settings.tmp" "$agy_settings"
fi

exec "$SBX_AGENT" "$@"
