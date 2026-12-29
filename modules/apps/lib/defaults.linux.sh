# shellcheck shell=bash
# modules/apps/lib/defaults.linux.sh — placeholder for app file-association helpers on WSL/Windows.
# Sourced by modules/apps/lib/backend.sh.

configure_app_defaults() {
    return 0
}

# No app of this system has a default-handler policy.
app_default_spec() {
    return 0
}
