#!/usr/bin/env bash
# Build the local v3 AI sandbox kit image to validate descriptor and Dockerfile.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
# The kit of rigz, or that of the module that claims sbx.kit.
# shellcheck source=modules/sbx/lib/kit.sh
source "$ROOT/modules/sbx/lib/kit.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
KIT_DIR="$(sbx_kit_path)"
IMAGE_TAG="${SBX_IMAGE_TAG:-local/ai-sandbox:latest}"
BUILDER_NAME="${BUILDX_BUILDER:-sbx-kits}"
dry_run=0
update_pins=0
DOCKERFILE="$KIT_DIR/ai-sandbox.dockerfile"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx build [OPTIONS]

Build the local v3 AI sandbox kit image to validate descriptor and Dockerfile.

Options:
  -t, --tag <image:tag>   Override target image tag (default: local/ai-sandbox:latest)
  -u, --update-pins       Bump the pinned Codex, Copilot, Antigravity, and RTK versions in the kit
                          Dockerfile to the latest releases, then prebuild the kit image with sbx
  -n, --dry-run           Print the docker buildx command without executing
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -t|--tag)
            IMAGE_TAG="${2:-}"
            if [[ -z "$IMAGE_TAG" ]]; then
                echo "❌ --tag requires an image:tag value" >&2
                exit 2
            fi
            shift 2
            ;;
        -u|--update-pins)
            update_pins=1
            shift
            ;;
        -n|--dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

# Print the latest release of each pinned tool as ARG=value lines; skip any that cannot be resolved
latest_pins() {
    local v url
    v="$(npm view @openai/codex version 2>/dev/null || true)"; [[ -n "$v" ]] && echo "CODEX_VERSION=$v"
    v="$(npm view @github/copilot version 2>/dev/null || true)"; [[ -n "$v" ]] && echo "COPILOT_VERSION=$v"
    # The cask URL carries the full Antigravity build id (version-build) used by the tarball path
    url="$(brew info --cask --json=v2 antigravity-cli 2>/dev/null | jq -r '.casks[0].url // empty' 2>/dev/null || true)"
    v="$(sed -nE 's|.*/antigravity-cli/([^/]+)/.*|\1|p' <<<"$url")"; [[ -n "$v" ]] && echo "AGY_VERSION=$v"
    v="$(curl -fsSI https://github.com/rtk-ai/rtk/releases/latest 2>/dev/null | sed -nE 's|^[Ll]ocation: .*/tag/([^[:space:]]+).*|\1|p')"
    [[ -n "$v" ]] && echo "RTK_VERSION=$v"
    return 0
}

if [[ "$update_pins" -eq 1 && "$SBX_KIT_OWNER" == 1 ]]; then
    echo "❌ -u/--update-pins is for the kit of rigz; the sandbox kit in use keeps its own versions: $KIT_DIR" >&2
    exit 4
fi
if [[ "$update_pins" -eq 1 ]]; then
    echo "==> Checking pinned sandbox tool versions ($DOCKERFILE)..."
    changed=0
    while IFS='=' read -r name latest; do
        current="$(sed -nE "s/^ARG ${name}=(.*)$/\1/p" "$DOCKERFILE")"
        if [[ -z "$current" || "$current" == "$latest" ]]; then
            printf "  ✅  %-16s %s\n" "$name" "${current:-unpinned}"
            continue
        fi
        if [[ "$dry_run" -eq 1 ]]; then
            printf "  ⬆️   %-16s %s -> %s available (review and bump: %s)\n" "$name" "$current" "$latest" "$(advice_command "rigz sbx build -u")"
        else
            printf "  ⬆️   %-16s %s -> %s\n" "$name" "$current" "$latest"
        fi
        changed=1
        if [[ "$dry_run" -eq 0 ]]; then
            sed -i.bak -E "s/^ARG ${name}=.*/ARG ${name}=${latest}/" "$DOCKERFILE" && rm -f "$DOCKERFILE.bak"
        fi
    done < <(latest_pins)
    if [[ "$dry_run" -eq 1 || "$changed" -eq 0 ]]; then
        exit 0
    fi
    echo "  ℹ️  Pins changed in $DOCKERFILE (tracked file: review and commit the bump)"
    if command -v sbx &>/dev/null; then
        echo "==> Prebuilding the kit image so the next sandbox starts without a rebuild..."
        sbx kit validate "$KIT_DIR" --kit-arg agent=agy
    fi
    exit 0
fi

build_cmd=(docker buildx build -f "$KIT_DIR/ai-sandbox.yaml" -t "$IMAGE_TAG" "$KIT_DIR")

if [[ "$dry_run" -eq 1 ]]; then
    printf '%s\n' "${build_cmd[*]}"
    exit 0
fi

if docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
    BUILDX_BUILDER="$BUILDER_NAME" "${build_cmd[@]}"
else
    "${build_cmd[@]}"
fi
