#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# lib/lint/lint-docs.sh
# Markdown lint for `just check`: the rumdl default rules (dead relative links, bad anchors,
# broken reference links, and style) plus the choices in .rumdl.toml.
# Fix what rumdl can fix with: rigz tool rumdl -f
# Usage: lint-docs.sh [path...]   default: every tracked or new (not ignored) *.md file

ROOT="$RIGZ_ROOT"

if ! command -v rumdl >/dev/null 2>&1; then
    echo "error: rumdl not found - install it: brew install rumdl" >&2
    exit 1
fi

files=("$@")
if [[ ${#files[@]} -eq 0 ]]; then
    cd "$ROOT"
    while IFS= read -r f; do files+=("$f"); done < <(git ls-files -co --exclude-standard '*.md')
fi
if [[ ${#files[@]} -eq 0 ]]; then
    echo "no Markdown files to check"
    exit 0
fi

exec rumdl check --config "$ROOT/.rumdl.toml" --deny-config-warnings --no-cache "${files[@]}" </dev/null
