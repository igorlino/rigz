#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-rumdl/rumdl.sh
# Install rumdl and lint Markdown in the current directory with a rule preset.
# The recipe is [no-cd]: it works on the caller's directory, not on the folder of rigz.

ROOT="$RIGZ_ROOT"
PRESETS="$ROOT/modules/tool-rumdl/data/rumdl-presets.json"
CALLER_PWD="$PWD"

show_usage() {
    cat <<'EOF_USAGE'
Usage: rigz tool rumdl [OPTIONS] [path...] [rumdl flags...]

Lint Markdown with rumdl. Paths default to the Markdown files of the current git
repo (tracked and new, not ignored), or "." outside a repo. Unknown flags go to rumdl.

Options:
  -p, --preset <name>  Rule set: links (broken links only), style (markdownlint
                       defaults without line length), all (every rumdl rule).
                       Default: this repo's rumdl config if one exists, else links.
  -f, --fix            Apply auto-fixes (the links preset has nothing to fix)
  -n, --dry-run        Show what --fix would change and write nothing
  -i, --install        Install rumdl via Homebrew if missing
  -c, --check          Check rumdl is installed and show the config found here
  -h, --help           Show this help message
EOF_USAGE
}

preset=""
fix=false
diff=false
do_install=false
do_check=false
paths=()
extra=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--preset)
            [[ $# -ge 2 ]] || { echo "error: $1 needs a value" >&2; exit 2; }
            preset="$2"; shift ;;
        -f|--fix) fix=true ;;
        -n|--dry-run) diff=true ;;
        -i|--install) do_install=true ;;
        -c|--check) do_check=true ;;
        -h|--help) show_usage; exit 0 ;;
        --) shift; paths+=("$@"); break ;;
        -*) extra+=("$1") ;;
        *) paths+=("$1") ;;
    esac
    shift
done

preset_names() { jq -r '.presets | keys | join(", ")' "$PRESETS"; }

if [[ -n "$preset" ]] && ! jq -e --arg p "$preset" '.presets[$p]' "$PRESETS" >/dev/null 2>&1; then
    echo "error: unknown preset '$preset' (choose: $(preset_names))" >&2
    exit 2
fi

# Nearest rumdl config at or above the caller's directory; empty when there is none.
find_config() {
    local dir="$CALLER_PWD" f
    while :; do
        for f in .rumdl.toml rumdl.toml .config/rumdl.toml; do
            [[ -f "$dir/$f" ]] && { echo "$dir/$f"; return 0; }
        done
        if [[ -f "$dir/pyproject.toml" ]] && grep -q '^\[tool\.rumdl' "$dir/pyproject.toml" 2>/dev/null; then
            echo "$dir/pyproject.toml"; return 0
        fi
        [[ "$dir" == "/" ]] && return 0
        dir="$(dirname -- "$dir")"
    done
}

install_rumdl() {
    echo "==> Installing rumdl..."
    if command -v rumdl >/dev/null 2>&1; then
        printf "  ✅  rumdl already installed: %s\n" "$(rumdl --version </dev/null 2>&1 | head -1)"
        return 0
    fi
    command -v brew >/dev/null 2>&1 || { echo "  ❌  Homebrew not found: install it, then retry" >&2; return 1; }
    brew install rumdl || true
    # Verify the result, not the exit code: brew can exit 0 without installing.
    if ! command -v rumdl >/dev/null 2>&1; then
        echo "  ❌  rumdl is still missing after brew install" >&2
        return 1
    fi
    printf "  ✅  installed %s\n" "$(rumdl --version </dev/null 2>&1 | head -1)"
}

check_rumdl() {
    local cfg
    echo "==> Checking rumdl..."
    if ! command -v rumdl >/dev/null 2>&1; then
        echo "  ❌  rumdl not installed: run: rigz tool rumdl -i" >&2
        return 1
    fi
    printf "  ✅  %s\n" "$(rumdl --version </dev/null 2>&1 | head -1)"
    cfg="$(find_config)"
    if [[ -n "$cfg" ]]; then
        echo "  ✅  config here: $cfg"
    else
        echo "  ℹ️   no rumdl config here: the links preset applies by default"
    fi
    echo "  presets: $(preset_names)"
}

[[ "$do_install" == true ]] && { install_rumdl; exit $?; }
[[ "$do_check" == true ]] && { check_rumdl; exit $?; }

if ! command -v rumdl >/dev/null 2>&1; then
    echo "error: rumdl not found: run: rigz tool rumdl -i" >&2
    exit 1
fi

flags=(check --no-cache)
used=""
if [[ -z "$preset" ]]; then
    cfg="$(find_config)"
    if [[ -n "$cfg" ]]; then
        flags+=(--config "$cfg")
        used="config $cfg"
    else
        preset="links"
        used="preset links (no rumdl config found)"
    fi
fi
if [[ -n "$preset" ]]; then
    flags+=(--no-config)
    en="$(jq -r --arg p "$preset" '.presets[$p].enable // [] | join(",")' "$PRESETS")"
    dis="$(jq -r --arg p "$preset" '.presets[$p].disable // [] | join(",")' "$PRESETS")"
    [[ -n "$en" ]] && flags+=(--enable "$en")
    [[ -n "$dis" ]] && flags+=(--disable "$dis")
    [[ -n "$used" ]] || used="preset $preset"
fi
[[ "$diff" == true ]] && flags+=(--diff)
[[ "$fix" == true && "$diff" == false ]] && flags+=(--fix)

if [[ ${#paths[@]} -eq 0 ]]; then
    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        while IFS= read -r f; do paths+=("$f"); done < <(git ls-files -co --exclude-standard -- '*.md')
    else
        paths=(.)
    fi
    if [[ ${#paths[@]} -eq 0 ]]; then
        echo "no Markdown files here"
        exit 0
    fi
fi

echo "==> rumdl: $used, ${#paths[@]} path(s)" >&2
exec rumdl "${flags[@]}" "${extra[@]+"${extra[@]}"}" "${paths[@]}" </dev/null
