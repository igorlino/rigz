#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/skill-eval/skill-image.sh
# Build, inspect, relock, or remove the sandbox image used by `rigz ai skill-eval`.

ROOT="$RIGZ_ROOT"
IMAGE="${RIGZ_SKILLEVAL_IMAGE:-rigz-skillevaluator:latest}"
CONTEXT="$ROOT/modules/skill-eval/assets/skillevaluator"

show_usage() {
    cat <<'USAGE'
Usage: rigz ai skill-image [OPTIONS]

Build the SkillEvaluator sandbox image if it is missing. The build is the only
step that uses the network. Every Python dependency and the SkillSpector wheel
are installed with --require-hashes from modules/skill-eval/assets/skillevaluator/requirements.txt,
and the base image is pinned by digest.

Options:
  -r, --rebuild              Rebuild from scratch (no cache)
  -s, --status               Show whether the image exists and its versions
  -L, --lock <x.y.z>         Re-resolve and rewrite the hashed lock for this SkillEvaluator
                             version (runs uv in a container), then rebuild
  -S, --spector <x.y.z>      With --lock: SkillSpector release to pin (default: keep current)
  -x, --remove               Remove the image
  -h, --help                 Show this help message
USAGE
}

rebuild=false
status=false
remove=false
lock_version=""
spector_version=""

need_value() { [[ $# -ge 2 && "$2" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: $1 needs a version like 1.2.3" >&2; exit 2; }; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        -r|--rebuild) rebuild=true ;;
        -s|--status) status=true ;;
        -x|--remove) remove=true ;;
        -L|--lock) need_value "$@"; lock_version="$2"; shift ;;
        -S|--spector) need_value "$@"; spector_version="$2"; shift ;;
        -h|--help) show_usage; exit 0 ;;
        *) echo "error: unknown option '$1'" >&2; show_usage >&2; exit 2 ;;
    esac
    shift
done

if [[ -n "$spector_version" && -z "$lock_version" ]]; then
    echo "error: --spector needs --lock" >&2
    exit 2
fi

command -v docker >/dev/null 2>&1 || { echo "error: docker not found (https://docs.docker.com/get-docker/)" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "error: docker daemon is not running" >&2; exit 1; }

have_image() { docker image inspect "$IMAGE" >/dev/null 2>&1; }

if [[ "$remove" == true ]]; then
    if have_image; then docker image rm "$IMAGE" >/dev/null; echo "removed $IMAGE"; else echo "$IMAGE not present"; fi
    exit 0
fi

if [[ "$status" == true ]]; then
    if have_image; then
        echo "image:  $IMAGE"
        echo "built:  $(docker image inspect -f '{{.Created}}' "$IMAGE")"
        echo "tool:   $(docker run --rm --network none "$IMAGE" --version 2>&1 | tail -1)"
        exit 0
    fi
    echo "$IMAGE not built; run: rigz ai skill-image" >&2
    exit 1
fi

if [[ -n "$lock_version" ]]; then
    in_file="$CONTEXT/requirements.in"
    if [[ -z "$spector_version" ]]; then
        spector_version="$(sed -n 's#.*/download/v\([0-9.]*\)/skillspector-.*#\1#p' "$in_file" | head -1)"
        [[ -n "$spector_version" ]] || { echo "error: cannot read the SkillSpector version from requirements.in; pass --spector" >&2; exit 1; }
    fi
    base="$(sed -n 's/^FROM //p' "$CONTEXT/Dockerfile" | head -1)"
    printf 'skillevaluator[tier2]==%s\nskillspector @ https://github.com/NVIDIA/SkillSpector/releases/download/v%s/skillspector-%s-py3-none-any.whl\n' \
        "$lock_version" "$spector_version" "$spector_version" > "$in_file"
    echo "Resolving hashed lock (SkillEvaluator $lock_version, SkillSpector $spector_version)"
    docker run --rm -v "$CONTEXT:/w" -w /w "$base" sh -c \
        'pip install -q --no-cache-dir uv >/dev/null 2>&1 && uv pip compile requirements.in --universal --python-version 3.12 --generate-hashes -q -o /tmp/req.txt && cp /tmp/req.txt requirements.txt'
    grep -q "^skillevaluator==$lock_version " "$CONTEXT/requirements.txt" || { echo "error: lock does not pin skillevaluator==$lock_version" >&2; exit 1; }
    rebuild=true
fi

if have_image && [[ "$rebuild" == false ]]; then
    echo "$IMAGE already built (use -r to rebuild)"
    exit 0
fi

args=(build -t "$IMAGE")
[[ "$rebuild" == true ]] && args+=(--no-cache)
args+=("$CONTEXT")

echo "Building $IMAGE (network needed once: PyPI, GitHub releases)"
docker "${args[@]}"

if ! have_image; then
    echo "error: build reported success but $IMAGE is missing" >&2
    exit 1
fi
echo "built $IMAGE"
