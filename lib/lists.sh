# shellcheck shell=bash
# lists.sh: sourced by a script that reads a data list of its module.
#
#   rigz_list <file of the module>
#
# prints the path that the script reads. That is the file itself, unless an overlay changes the
# list: a module of an overlay that names this module in "uses" and has a file of the same name
# in its data folder adds entries, leaves entries out, or puts its own in the place of one
# (docs/overlays.md). rigz then gives a copy with these changes in RIGZ_LISTS, one line
# "<file name><tab><path>" for each such list.
#
# A script that writes the list (an update of the pins) writes the file of the module, never
# the copy.
rigz_list() {
    local own="$1" name path
    name="${own##*/}"
    while IFS=$'\t' read -r file path; do
        if [[ "$file" == "$name" && -f "$path" ]]; then
            printf '%s\n' "$path"
            return 0
        fi
    done <<<"${RIGZ_LISTS:-}"
    printf '%s\n' "$own"
}

# rigz_list_left <file of the module>
#
# prints the keys that were in the list once and are not any more, one per line: an entry that
# rigz or an overlay took out, or the entries of an overlay that was removed. rigz keeps the
# record (RIGZ_LISTS_LEFT, one line "<file name><tab><path>" for each list); a key that comes
# back leaves it. The key of a line of a Brewfile is its kind and its name, as in "brew:jq".
#
# What is in it and still installed is what the check of the owner names, and what its command
# removes after a question. Nothing is printed without the record or without jq.
#
# rigz_list_left <file of the module> <field>
#
# prints "<key><tab><the field of the entry as it last was>" instead, for an owner whose
# entries name what is installed in a field, as the id of an extension. An entry without the
# field is left out.
rigz_list_left() {
    local name="${1##*/}" field="${2:-}" file path
    while IFS=$'\t' read -r file path; do
        if [[ "$file" == "$name" && -f "$path" ]]; then
            if [[ -n "$field" ]]; then
                jq -r --arg f "$field" '(.left // {}) | to_entries[] | select(.value.entry[$f]? | type == "string" and . != "") | "\(.key)\t\(.value.entry[$f])"' "$path" 2>/dev/null || true
                return 0
            fi
            jq -r '(.left // {}) | keys[]' "$path" 2>/dev/null || true
            return 0
        fi
    done <<<"${RIGZ_LISTS_LEFT:-}"
    return 0
}

# rigz_list_left_file <file of the module>
#
# prints the path of the record itself, for an owner that needs a whole entry as it last was
# (.left.<key>.entry), or nothing when there is no record.
rigz_list_left_file() {
    local name="${1##*/}" file path
    while IFS=$'\t' read -r file path; do
        if [[ "$file" == "$name" && -f "$path" ]]; then
            printf '%s\n' "$path"
            return 0
        fi
    done <<<"${RIGZ_LISTS_LEFT:-}"
    return 0
}

# rigz_left_confirm <yes: 1 or 0> <question>
#
# asks before a command removes what left a list. With yes 1 (the flag -y) it asks nothing.
# Without a terminal and without -y it removes nothing and returns 3: the answer is a person's.
rigz_left_confirm() {
    local yes="$1" question="$2" answer=""
    [[ "$yes" == 1 ]] && return 0
    if [[ ! -t 0 ]]; then
        echo "  ⚠️   Nothing was removed: this needs your answer. Run it in a terminal, or add -y." >&2
        return 3
    fi
    read -r -p "  $question [y/N] " answer || true
    [[ "$answer" == [yY]* ]]
}
