# shellcheck shell=bash
# left.sh: sourced by chrome.macos.sh and chrome.linux.sh. The extensions that left the list of
# curated extensions, of rigz or of an overlay, and are still installed in a profile of Chrome.
#
# rigz does not install an extension of Chrome: it opens the Web Store, and the person adds it.
# So rigz does not remove one either. A profile of Chrome is Chrome's own, and a folder deleted
# from it breaks the profile. This file names what left and where Chrome removes it.

# left_extensions prints "<key><tab><id><tab><profile>" for each, one per line. An extension
# that is in the list again under another key has not left.
left_extensions() {
    local key id found
    if declare -F chrome_dir_unreadable >/dev/null && chrome_dir_unreadable; then
        return 0
    fi
    while IFS=$'\t' read -r key id; do
        [[ "$id" =~ ^[a-p]{32}$ ]] || continue
        jq -e --arg i "$id" 'any(.[]; .id == $i)' "$EXT_DB" >/dev/null 2>&1 && continue
        found="$(find_installed_ext "$id")" || continue
        printf '%s\t%s\t%s\n' "$key" "$id" "${found%%$'\t'*}"
    done < <(rigz_list_left "$EXT_DB" id)
}

# cmd_left <json: true or false>: lists them, with the page of Chrome that removes each.
cmd_left() {
    local json_out="$1" rows key id profile
    rows="$(left_extensions)"
    if [[ "$json_out" == "true" ]]; then
        jq -Rn '{left: [inputs | select(length > 0) | split("\t")
            | {key: .[0], id: .[1], profile: .[2], remove: ("chrome://extensions/?id=" + .[1])}]}' <<<"$rows"
        return 0
    fi
    echo "==> Chrome extensions that left the list..."
    if [[ -z "$rows" ]]; then
        echo "  ✅  Nothing to remove: no extension that left the list is installed"
        return 0
    fi
    while IFS=$'\t' read -r key id profile; do
        printf "  %-24s profile: %-12s chrome://extensions/?id=%s\n" "$key" "$profile" "$id"
    done <<<"$rows"
    echo "  Chrome removes an extension, not rigz: open the address in that profile and choose Remove."
}
