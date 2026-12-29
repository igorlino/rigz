#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are consumed by the scripts that source this file
# modules/skill-eval/lib/skill-sandbox.sh
# Shared sandbox settings for `rigz ai skill-eval`.
# One place for the container hardening, so the two commands cannot drift apart.

IMAGE="${RIGZ_SKILLEVAL_IMAGE:-rigz-skillevaluator:latest}"
STATE_ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/rigz/modules/skill-eval"

# Flags every sandboxed run gets. Network access is added per command (default: none).
SANDBOX_FLAGS=(
    --rm
    --read-only
    --cap-drop ALL
    --security-opt no-new-privileges
    --pids-limit 256
    --memory 2g
    --tmpfs "/tmp:rw,size=512m"
)

# Fail early, with a useful message, when Docker or the image is not ready.
sandbox_require_docker() {
    command -v docker >/dev/null 2>&1 || { echo "error: docker not found (https://docs.docker.com/get-docker/)" >&2; exit 1; }
    docker info >/dev/null 2>&1 || { echo "error: docker daemon is not running" >&2; exit 1; }
}

# Build the image on first use. Build chatter goes to stderr so JSON on stdout stays pure.
sandbox_require_image() {
    local root="$1"
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        bash "$root/modules/skill-eval/skill-image.sh" >&2
    fi
}
