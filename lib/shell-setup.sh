# shellcheck shell=bash
# lib/shell-setup.sh — the two things that rigz keeps outside its own folders: one
# marked block in ~/.zshrc, and the shims in ~/.local/bin. setup writes them, setup -u removes
# them, and doctor checks them, all through this file.
#
# Neither holds a path into rigz. The block evaluates `rigz shell init zsh`, and a shim runs
# `rigz ai <agent>`, so an upgrade or a moved folder cannot leave a stale path behind.
#
# rigz never overwrites a file that it did not write: a shim with another content is kept and
# reported, and the caller fails. Only text between the two markers is replaced in ~/.zshrc.
#
# RIGZ_SHIM_DIR overrides the shim folder, and RIGZ_ZSHRC the startup file (tests).

RIGZ_BLOCK_START="# >>> rigz (managed by rigz setup; do not edit) >>>"
RIGZ_BLOCK_END="# <<< rigz <<<"
# shellcheck disable=SC2016  # the startup file must hold this text, not its value
RIGZ_BLOCK_LINE='command -v rigz >/dev/null 2>&1 && eval "$(rigz shell init zsh)"'
RIGZ_SHIM_MARK="# managed by rigz"

shell_shim_dir() { printf '%s\n' "${RIGZ_SHIM_DIR:-$HOME/.local/bin}"; }
shell_zshrc() { printf '%s\n' "${RIGZ_ZSHRC:-$HOME/.zshrc}"; }

# Prints the name of every shim, one per line. s-<agent> is the sandbox of the agent itself,
# sbx-<agent> is the microVM, and dc-<agent> is the dev container of the project.
# antigravity is the long name of agy.
shell_shim_names() {
    local agent
    for agent in claude agy antigravity codex copilot; do
        printf 's-%s\nsbx-%s\ndc-%s\n' "$agent" "$agent" "$agent"
    done
}

# Prints the file content of the shim $1.
shell_shim_body() {
    local name="$1" agent tier
    case "$name" in
        sbx-*) tier=sbx; agent="${name#sbx-}" ;;
        dc-*) tier=devcontainer; agent="${name#dc-}" ;;
        s-*) tier=seatbelt; agent="${name#s-}" ;;
        *) return 1 ;;
    esac
    [[ "$agent" == antigravity ]] && agent=agy
    printf '#!/usr/bin/env bash\n%s\nexec rigz ai %s -r -s %s "$@"\n' "$RIGZ_SHIM_MARK" "$agent" "$tier"
}

# Prints the state of the shim $1: ok, missing, stale (written by rigz, other content) or
# foreign (a file or a link that rigz did not write).
shell_shim_state() {
    local file
    file="$(shell_shim_dir)/$1"
    if [[ ! -e "$file" && ! -L "$file" ]]; then
        echo missing
    elif [[ -L "$file" ]] || ! grep -qsFx -- "$RIGZ_SHIM_MARK" "$file"; then
        echo foreign
    elif [[ -x "$file" && "$(cat "$file")" == "$(shell_shim_body "$1")" ]]; then
        echo ok
    else
        echo stale
    fi
}

# Writes every shim. A foreign file is kept and named, and the result is then 1.
shell_shims_install() {
    local dir name rc=0
    dir="$(shell_shim_dir)"
    mkdir -p "$dir"
    while IFS= read -r name; do
        if [[ "$(shell_shim_state "$name")" == foreign ]]; then
            printf '  ❌  %s was not written by rigz, so it is kept. Move or delete it, then run: rigz setup\n' "$dir/$name" >&2
            rc=1
            continue
        fi
        # A new file and a rename: a write into the old file would go through a link.
        shell_shim_body "$name" > "$dir/$name.rigz-new"
        chmod +x "$dir/$name.rigz-new"
        mv -f "$dir/$name.rigz-new" "$dir/$name"
    done < <(shell_shim_names)
    return "$rc"
}

# Removes the shims that rigz wrote, and no other file.
shell_shims_remove() {
    local dir name
    dir="$(shell_shim_dir)"
    while IFS= read -r name; do
        case "$(shell_shim_state "$name")" in ok | stale) rm -f "$dir/$name" ;; esac
    done < <(shell_shim_names)
    shell_old_names_remove
}

# The names of the old tool: tz runs rigz, and tzh runs rigz help. Only `rigz migrate` writes
# them, on a machine that had the old tool; setup writes none, and setup -u removes them.
# These scripts are the form without justz. With justz on the machine, rigz asks it for a shim
# on files of rigz in their place (rigz overlay names), so that a bare command name works.
shell_old_names() { printf 'tz\ntzh\n'; }

# Prints the file content of the old name $1.
shell_old_name_body() {
    local words="rigz"
    [[ "$1" == tzh ]] && words="rigz help"
    printf '#!/usr/bin/env bash\n%s\nexec %s "$@"\n' "$RIGZ_SHIM_MARK" "$words"
}

# Writes the old names. A file that rigz did not write is kept and named, and the result is 1.
shell_old_names_install() {
    local dir name rc=0
    dir="$(shell_shim_dir)"
    mkdir -p "$dir"
    while IFS= read -r name; do
        if [[ -e "$dir/$name" || -L "$dir/$name" ]] && { [[ -L "$dir/$name" ]] || ! grep -qsFx -- "$RIGZ_SHIM_MARK" "$dir/$name"; }; then
            printf '  ❌  %s was not written by rigz, so it is kept.\n' "$dir/$name" >&2
            rc=1
            continue
        fi
        shell_old_name_body "$name" > "$dir/$name.rigz-new"
        chmod +x "$dir/$name.rigz-new"
        mv -f "$dir/$name.rigz-new" "$dir/$name"
    done < <(shell_old_names)
    return "$rc"
}

# Removes the old names that rigz wrote, and no other file.
shell_old_names_remove() {
    local dir name
    dir="$(shell_shim_dir)"
    while IFS= read -r name; do
        if [[ -f "$dir/$name" && ! -L "$dir/$name" ]] && grep -qsFx -- "$RIGZ_SHIM_MARK" "$dir/$name"; then
            rm -f "$dir/$name"
        fi
    done < <(shell_old_names)
    shell_old_name_shim_remove
}

# Removes the old name where it is a shim of justz on the files of rigz: justz takes its own
# stubs away, and the files and the record of rigz go. A shim of another project stays.
shell_old_name_shim_remove() {
    local state="${XDG_STATE_HOME:-$HOME/.local/state}/rigz" owner
    command -v justz &>/dev/null && command -v jq &>/dev/null || return 0
    owner="$(justz shim list --json 2>/dev/null | jq -r '.shims[]? | select(.name == "tz") | .justfile' 2>/dev/null || true)"
    [[ -n "$owner" && "$owner" -ef "$state/names/tz/justfile" ]] || return 0
    justz shim remove tz >/dev/null 2>&1 || return 0
    rm -rf "$state/names/tz"
    if [[ -f "$state/names.json" ]]; then
        jq 'del(.tz)' "$state/names.json" > "$state/names.json.rigz-new" && mv -f "$state/names.json.rigz-new" "$state/names.json"
    fi
}

# Prints the file $1 without the block of rigz.
shell_block_strip() {
    awk -v start="$RIGZ_BLOCK_START" -v end="$RIGZ_BLOCK_END" '
        $0 == start { skip = 1; next }
        skip && $0 == end { skip = 0; next }
        !skip { print }
    ' "$1"
}

# Prints the block.
shell_block_text() { printf '%s\n%s\n%s\n' "$RIGZ_BLOCK_START" "$RIGZ_BLOCK_LINE" "$RIGZ_BLOCK_END"; }

# Prints the state of the block in the startup file: ok, missing or stale.
shell_block_state() {
    local file have
    file="$(shell_zshrc)"
    [[ -f "$file" ]] || { echo missing; return 0; }
    have="$(awk -v start="$RIGZ_BLOCK_START" -v end="$RIGZ_BLOCK_END" '
        $0 == start { on = 1 }
        on { print }
        on && $0 == end { on = 0 }
    ' "$file")"
    if [[ -z "$have" ]]; then
        echo missing
    elif [[ "$have" == "$(shell_block_text)" ]]; then
        echo ok
    else
        echo stale
    fi
}

# Puts the block at the end of the startup file, once. Every other line stays as it is.
shell_block_install() {
    local file body
    file="$(shell_zshrc)"
    [[ -e "$file" ]] || : > "$file"
    [[ "$(shell_block_state)" == ok ]] && return 0
    body="$(shell_block_strip "$file")"
    # Written into the file, not renamed over it: the file may be a link of a dotfile manager.
    { [[ -n "$body" ]] && printf '%s\n\n' "$body"; shell_block_text; } > "$file.rigz-new"
    cat "$file.rigz-new" > "$file"
    rm -f "$file.rigz-new"
}

# Takes the block out of the startup file.
shell_block_remove() {
    local file body
    file="$(shell_zshrc)"
    [[ -f "$file" && "$(shell_block_state)" != missing ]] || return 0
    body="$(shell_block_strip "$file")"
    printf '%s\n' "$body" > "$file.rigz-new"
    cat "$file.rigz-new" > "$file"
    rm -f "$file.rigz-new"
}
