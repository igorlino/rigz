#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# The folder of the person: a path without a leading / is below it, not below the modules.
CALLER_PWD="$PWD"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path

# The folder that holds the Feature, until it is in a registry.
FEATURE_SOURCE="https://github.com/igorlino/rigz/tree/main/features/src/rigz"

show_usage() {
    cat <<'EOF_USAGE'
Usage: rigz tool devcontainer [OPTIONS] [path]

Check the dev container of a repository for rigz. rigz does not run as root, so the container
needs a user; the rigz Feature installs rigz and sets up that user while the image is built.

Options:
  -c, --check      Check each devcontainer.json of the repository (the default): it can be read,
                   its user is not root, and it names the rigz Feature
  -s, --snippet    Print the lines of devcontainer.json that add the rigz Feature and a user
  -i, --install    Install the dev container CLI (devcontainer) via Homebrew if missing
  -h, --help       Show this help message

[path] is the repository (default: the current folder).

Exit codes: 0 in order (a note does not fail), 1 a file cannot be read or its user is root,
2 wrong usage, 4 the folder has no devcontainer.json.
EOF_USAGE
}

print_snippet() {
    cat <<EOF_SNIPPET
The Feature is not in a registry yet. Copy its folder into .devcontainer/ of the repository
($FEATURE_SOURCE), then add to devcontainer.json:

  "features": {
    "ghcr.io/devcontainers/features/common-utils:2": {},
    "./rigz": {}
  },
  "remoteUser": "vscode"

common-utils makes the user vscode in an image that has root only; an image of
mcr.microsoft.com/devcontainers has that user already. Options of the Feature: version, setup,
modules ($FEATURE_SOURCE).
EOF_SNIPPET
}

install_cli() {
    echo "==> Checking the dev container CLI..."
    if command -v devcontainer &>/dev/null; then
        printf "  ✅  devcontainer is already installed: %s\n" "$(devcontainer --version 2>&1 | head -n 1)"
        return 0
    fi
    if ! command -v brew &>/dev/null; then
        echo "  ❌  Homebrew not found. Install the CLI yourself: npm install -g @devcontainers/cli" >&2
        exit 1
    fi
    echo "  → Installing devcontainer via Homebrew..."
    brew install devcontainer || true
    # brew can exit 0 without installing anything, so look for the program.
    if command -v devcontainer &>/dev/null; then
        printf "  ✅  Installed devcontainer: %s\n" "$(devcontainer --version 2>&1 | head -n 1)"
    else
        echo "  ❌  brew install devcontainer finished but devcontainer is not on PATH" >&2
        exit 1
    fi
}

# config_files <repository>: the devcontainer.json files of a repository, one per line, in the
# three places of the specification.
config_files() {
    local repo="$1" f
    for f in "$repo/.devcontainer/devcontainer.json" "$repo/.devcontainer.json" "$repo"/.devcontainer/*/devcontainer.json; do
        [[ -f "$f" ]] && printf '%s\n' "$f"
    done
    return 0
}

# read_config <file>: print the file as plain JSON. A devcontainer.json may hold comments and
# trailing commas, which jq does not read; the dev container CLI does.
read_config() {
    local file="$1" out
    if out="$(jq -c . "$file" 2>/dev/null)"; then
        printf '%s\n' "$out"
        return 0
    fi
    command -v devcontainer &>/dev/null || return 3
    out="$(devcontainer read-configuration --workspace-folder "$(repo_of "$file")" --config "$file" 2>/dev/null </dev/null)" || return 1
    jq -ce '.configuration' <<<"$out" 2>/dev/null
}

# repo_of <file>: the repository of a devcontainer.json.
repo_of() {
    local dir
    dir="$(dirname "$1")"
    while [[ "$dir" == */.devcontainer || "$dir" == */.devcontainer/* ]]; do dir="$(dirname "$dir")"; done
    printf '%s\n' "$dir"
}

check_file() {
    local file="$1" config rc=0 user rigz loose
    printf "  %s\n" "$file"
    config="$(read_config "$file")" || rc=$?
    if [[ "$rc" -eq 3 ]]; then
        echo "    ❌  cannot be read: it has comments or trailing commas, and the dev container CLI is missing — run: rigz tool devcontainer -i"
        return 1
    elif [[ "$rc" -ne 0 || -z "$config" ]]; then
        echo "    ❌  cannot be read: it is not a devcontainer.json that the dev container CLI accepts"
        return 1
    fi
    rc=0
    user="$(jq -r '.remoteUser // .containerUser // ""' <<<"$config")"
    case "$user" in
        root | 0)
            echo "    ❌  the user is root, and rigz does not run as root — see: rigz tool devcontainer -s"
            rc=1
            ;;
        "") echo "    ℹ️   no remoteUser: the user is the one of the image; rigz needs one that is not root" ;;
        *) printf "    ✅  user: %s\n" "$user" ;;
    esac
    rigz="$(jq -r '(.features // {}) | keys[] | select(test("(^|/)rigz(:[^/]*)?$"))' <<<"$config" | head -n 1)"
    if [[ -n "$rigz" ]]; then
        printf "    ✅  rigz Feature: %s\n" "$rigz"
    else
        echo "    ℹ️   the rigz Feature is not named — see: rigz tool devcontainer -s"
    fi
    # A Feature without a version, or at latest, changes under the repository.
    loose="$(jq -r '(.features // {}) | keys[] | select(startswith("./") | not) | select((test(":[^/]+$") | not) or endswith(":latest"))' <<<"$config" | paste -sd' ' -)"
    [[ -n "$loose" ]] && printf "    ⚠️   no version, or latest: %s\n" "$loose"
    return "$rc"
}

check_repo() {
    local repo="$1" files file rc=0
    [[ -d "$repo" ]] || { echo "  ❌  $repo is not a folder" >&2; exit 2; }
    echo "==> Checking the dev container of $repo..."
    files="$(config_files "$repo")"
    if [[ -z "$files" ]]; then
        echo "  ℹ️   no devcontainer.json (looked in .devcontainer/ and for .devcontainer.json) — see: rigz tool devcontainer -s"
        exit 4
    fi
    while IFS= read -r file; do
        check_file "$file" || rc=1
    done <<<"$files"
    return "$rc"
}

mode="check" target=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check) mode="check"; shift ;;
        -s|--snippet) mode="snippet"; shift ;;
        -i|--install) mode="install"; shift ;;
        -h|--help) show_usage; exit 0 ;;
        -*)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
        *)
            [[ -z "$target" ]] || { echo "Only one path, and this is a second: $1" >&2; exit 2; }
            target="$1"; shift
            ;;
    esac
done

case "$mode" in
    snippet) print_snippet ;;
    install) install_cli ;;
    check)
        target="${target:-.}"
        [[ "$target" == /* ]] || target="$CALLER_PWD/$target"
        check_repo "${target%/.}"
        ;;
esac
