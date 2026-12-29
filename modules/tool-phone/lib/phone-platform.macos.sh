# shellcheck shell=bash
# modules/tool-phone/lib/phone-platform.macos.sh — the macOS part of `rigz tool phone`: disks under /Volumes.
# Sourced by modules/tool-phone/lib/phone-platform.sh, which states the contract.

PHONE_MNT_ROOT="${RIGZ_PHONE_MNT_ROOT:-/Volumes}"

# Homebrew is on PATH on a set-up Mac (bootstrap.sh and doctor see to it): nothing to prepare.
phone_platform_init() {
    :
}

# A path only loses its trailing slash.
phone_normalize_dest() {
    local dest="$1"
    [[ "$dest" == "/" ]] || dest="${dest%/}"
    printf '%s' "$dest"
}

# A disk that is not connected has no directory under /Volumes. A directory made there by hand
# (or left by a tool) is on the system disk: writing to it would fill that disk and leave
# nothing on the external one.
phone_dest_volume() {
    local rest
    case "$1" in
        "$PHONE_MNT_ROOT"/?*)
            rest="${1#"$PHONE_MNT_ROOT"/}"
            printf '%s' "$PHONE_MNT_ROOT/${rest%%/*}"
            ;;
    esac
}

# Mounted when df names the directory itself as the mount point. The name of the system disk
# under /Volumes is a link to /, which is always there.
phone_volume_mounted() {
    local line
    [[ -d "$1" ]] || return 1
    [[ ! -L "$1" ]] || return 0
    line="$(df -P -- "$1" 2>/dev/null | sed -n 2p)"
    # The mount point is what follows the capacity column. df pads that column with one space or
    # with several, by the width of the numbers, and a mount point can hold spaces itself.
    [[ "$line" =~ %[[:space:]]+(.*)$ && "${BASH_REMATCH[1]}" == "$1" ]]
}

phone_mount_hint() {
    printf 'Connect the disk "%s" and wait until it shows in Finder; check with: ls %s' "${1##*/}" "$PHONE_MNT_ROOT"
}

phone_dest_example() {
    printf '%s' '/Volumes/Photos/Pixel or /Users/you/Pictures/Pixel'
}
