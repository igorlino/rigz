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
