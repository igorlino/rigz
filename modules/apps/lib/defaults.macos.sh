# shellcheck shell=bash
# modules/apps/lib/defaults.macos.sh — default-handler (file type) policy via duti. Sourced by modules/apps/lib/backend.sh.

# Default-handler policy per app, from the catalog (.default_handler), as rigz passes it: "<bundle id> <uti> <uti>...".
# Empty output = app has none. <KEY>_BUNDLE_ID env var (e.g. MDHERO_BUNDLE_ID) overrides the bundle id.
# Needs duti to read/write LaunchServices. duti fails with error -50 on ".ext" arguments that
# resolve to dynamic UTIs, so the spec lists real UTIs (formats without a UTI, like rar, are skipped);
# the "extensions" field in the JSON is documentation only.
app_default_spec() {
    local spec override_var override
    spec="${APP_DEFAULT[$1]:-}"
    [[ -z "$spec" ]] && return 0
    override_var="$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')_BUNDLE_ID"
    override="${!override_var:-}"
    if [[ -n "$override" ]]; then
        spec="$override ${spec#* }"
    fi
    echo "$spec"
}

# Prints the bundle id of the current default handler for UTI $1 (empty if unknown).
uti_default_handler() {
    duti -d "$1" 2>/dev/null | sed -n '1p'
}

# Prints UTIs (space separated) from the app's spec that it is not the default for.
app_missing_defaults() {
    local spec bid uti missing=""
    spec="$(app_default_spec "$1")"
    read -r bid spec <<<"$spec"
    for uti in $spec; do
        [[ "$(uti_default_handler "$uti")" == "$bid" ]] || missing="$missing $uti"
    done
    echo "${missing# }"
}

configure_app_defaults() {
    local key="$1" dry_run="${2:-false}" spec bid uti set_list="" failed=""
    spec="$(app_default_spec "$key")"
    [[ -z "$spec" ]] && return 0
    read -r bid spec <<<"$spec"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] brew install duti (if missing) && duti -s %s <%s> all\n" "$bid" "${spec// /,}"
        return 0
    fi
    if ! command -v duti &>/dev/null && command -v brew &>/dev/null; then
        echo "  → Installing 'duti' (default app setter) via Homebrew..."
        brew install duti || true
    fi
    if ! command -v duti &>/dev/null; then
        printf "  ⚠️   duti not found; cannot set %s as default app (brew install duti)\n" "$key"
        return 0
    fi
    for uti in $spec; do
        if [[ "$(uti_default_handler "$uti")" == "$bid" ]]; then
            continue
        elif duti -s "$bid" "$uti" all 2>/dev/null; then
            set_list="$set_list $uti"
        else
            failed="$failed $uti"
        fi
    done
    if [[ -n "$set_list" ]]; then
        printf "  ✅  Set %s as default app for:%s\n" "$key" "$set_list"
    else
        [[ -z "$failed" ]] && printf "  ✅  %s already default for all its file types\n" "$key"
    fi
    [[ -n "$failed" ]] && printf "  ⚠️   Failed to set %s default for:%s\n" "$key" "$failed"
    return 0
}
