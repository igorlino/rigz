# shellcheck shell=bash
# left.sh: sourced by vscode.macos.sh and vscode.linux.sh. The extensions that left the list of
# curated extensions, of rigz or of an overlay, and are still installed.
#
# An extension that leaves the list is uncurated from then on, and the check fails on it as on
# any other. What this file adds is the difference: -x uncurated removes every extension that is
# not in the list, also one that the person installed by hand; -x left removes only those that
# rigz itself once installed from the list, after a question.

# left_extensions prints "<id>" for each, one per line. An extension that is in the list again
# under another key, or that has an active temporary grant, has not left.
left_extensions() {
    local id lower installed
    installed="$(get_installed_extensions ids || true)"
    # On WSL2 the extensions of the Windows host count as installed too.
    if declare -F get_host_installed_extensions >/dev/null && resolve_win_host_ext_dir >/dev/null 2>&1; then
        installed+=$'\n'"$(get_host_installed_extensions ids || true)"
    fi
    while IFS=$'\t' read -r _ id; do
        [[ -n "$id" ]] || continue
        lower="$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')"
        grep -qxF "$lower" <<<"$installed" || continue
        is_curated_or_child_id "$id" && continue
        is_extra_id active "$id" && continue
        printf '%s\n' "$id"
    done < <(rigz_list_left "$VSCODE_EXT_JSON" id)
}

# remove_left_extensions <yes: 1 or 0>: removes them after a question. Returns 3 when the
# question has nobody to answer it, and 1 when a removal failed.
remove_left_extensions() {
    local assume_yes="$1" ids=() id rc=0
    require_catalog || return 1
    require_extra || return 1
    mapfile -t ids < <(left_extensions)
    echo "==> VS Code extensions that left the list..."
    if [[ ${#ids[@]} -eq 0 ]]; then
        echo "  ✅  Nothing to remove: no extension that left the list is installed"
        return 0
    fi
    printf "  %s\n" "${ids[@]}"
    rigz_left_confirm "$assume_yes" "Uninstall these ${#ids[@]} extension(s) from VS Code?" || rc=$?
    if [[ "$rc" -eq 3 ]]; then
        return 3
    elif [[ "$rc" -ne 0 ]]; then
        echo "  Nothing was removed."
        return 0
    fi
    for id in "${ids[@]}"; do
        remove_vscode_extensions "$id" || rc=1
    done
    return "$rc"
}
