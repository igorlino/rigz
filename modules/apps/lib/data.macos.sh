# shellcheck shell=bash
# modules/apps/lib/data.macos.sh — where an app of the catalog is installed. Sourced by
# modules/apps/lib/backend.sh. Needs: APPS_DIR, USER_APPS_DIR.

is_app_installed() {
    local _source_type="$1" _pkg_id="$2" app_bundle="$3"
    if [[ -d "$APPS_DIR/$app_bundle" || -d "$USER_APPS_DIR/$app_bundle" ]]; then
        return 0
    fi
    return 1
}

# Prints the installed path of bundle $1 (APPS_DIR first, then USER_APPS_DIR).
installed_app_path() {
    if [[ -d "$APPS_DIR/$1" ]]; then
        echo "$APPS_DIR/$1"
    elif [[ -d "$USER_APPS_DIR/$1" ]]; then
        echo "$USER_APPS_DIR/$1"
    fi
}
