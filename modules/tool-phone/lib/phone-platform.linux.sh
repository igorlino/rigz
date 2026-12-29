# shellcheck shell=bash
# modules/tool-phone/lib/phone-platform.linux.sh — the Linux and WSL2 part of `rigz tool phone`: Windows drive
# letters and drives under /mnt. Sourced by modules/tool-phone/lib/phone-platform.sh, which states the contract.

PHONE_MNT_ROOT="${RIGZ_PHONE_MNT_ROOT:-/mnt}"

phone_platform_init() {
    ensure_brew_in_path
}

# D:\Photos or D:/Photos -> <mnt>/d/Photos; anything else only loses its trailing slash.
phone_normalize_dest() {
    local dest="$1" letter rest
    if [[ "$dest" =~ ^([A-Za-z]):[\\/]?(.*)$ ]]; then
        letter="${BASH_REMATCH[1],,}"
        rest="${BASH_REMATCH[2]//\\//}"
        rest="${rest%/}"
        dest="$PHONE_MNT_ROOT/$letter${rest:+/$rest}"
    fi
    [[ "$dest" == "/" ]] || dest="${dest%/}"
    printf '%s' "$dest"
}

# A Windows drive that is not mounted is an empty directory on the Linux disk: writing there
# would fill the WSL disk and leave nothing on the drive.
phone_dest_volume() {
    if [[ "$1" =~ ^"$PHONE_MNT_ROOT"/([a-z])(/|$) ]]; then
        printf '%s' "$PHONE_MNT_ROOT/${BASH_REMATCH[1]}"
    fi
}

phone_volume_mounted() {
    mountpoint -q "$1" 2>/dev/null
}

phone_mount_hint() {
    local letter="${1##*/}"
    printf 'Connect drive %s:, then mount it: sudo mkdir -p %s && sudo mount -t drvfs %s: %s' "${letter^^}" "$1" "${letter^^}" "$1"
}

phone_dest_example() {
    printf '%s' '/mnt/d/Photos or D:\Photos'
}
