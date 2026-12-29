#!/usr/bin/env bash
# Show, grant, or revoke this user's access to /dev/kvm, which Docker Sandboxes (sbx) needs to
# start a microVM. The grant is temporary: an ACL entry on the device node, gone when WSL restarts.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

KVM_DEVICE="${RIGZ_KVM_DEVICE:-/dev/kvm}"
KVM_USER="${USER:-$(id -un)}"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx kvm [OPTIONS]

Show, grant, or revoke access to /dev/kvm for Docker Sandbox microVMs (a grant lasts until WSL restarts).

Options:
  -c, --check       Show who can use /dev/kvm and how (default action); exit 1 without access
  -g, --grant       Grant this user access until WSL restarts (setfacl as root; needs the acl package)
  -r, --revoke      Remove that temporary grant
  -n, --dry-run     With -g or -r, print the command without running it
  -h, --help        Show this help message

The grant lets every process that runs as you talk to the kernel's KVM interface. That is a larger
kernel surface than before, and nothing else: no root rights and no access to other users' files.
For a grant that survives a restart, add yourself to the kvm group: sudo usermod -aG kvm "$USER",
then open a new shell (under WSL: wsl --shutdown).
The password prompt of sudo needs a terminal. Without one, -g and -r print the command for you to run and exit 3.
EOF
}

action=check
dry_run=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check) action=check; shift ;;
        -g|--grant) action=grant; shift ;;
        -r|--revoke) action=revoke; shift ;;
        -n|--dry-run) dry_run=1; shift ;;
        -h|--help) show_usage; exit 0 ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

has_access() { [[ -r "$KVM_DEVICE" && -w "$KVM_DEVICE" ]]; }

# acl_grant succeeds when the device carries an ACL entry for this user with read and write.
acl_grant() {
    command -v getfacl &>/dev/null || return 1
    local acl
    acl="$(getfacl "$KVM_DEVICE" 2>/dev/null || true)"
    grep -qE "^user:${KVM_USER}:rw" <<<"$acl"
}

in_group_now() { [[ " $(id -nG 2>/dev/null) " == *" kvm "* ]]; }

# in_group_file: the group database lists the user, whether or not this shell was started since.
in_group_file() {
    local members
    members="$(getent group kvm 2>/dev/null | cut -d: -f4)"
    [[ ",$members," == *",$KVM_USER,"* ]]
}

missing_device_hint() {
    if is_wsl; then
        echo "      WSL2 needs 'nestedVirtualization=true' under [wsl2] in %USERPROFILE%\\.wslconfig, then 'wsl --shutdown'."
    else
        echo "      The kernel has no KVM device: enable virtualization in the firmware, and load the kvm module."
    fi
}

do_check() {
    echo "==> Access to $KVM_DEVICE for $KVM_USER..."
    if [[ ! -e "$KVM_DEVICE" ]]; then
        printf "  ❌  %-10s %s does not exist\n" "device" "$KVM_DEVICE"
        missing_device_hint
        return 1
    fi
    if has_access; then
        if acl_grant; then
            printf "  ✅  %-10s temporary grant (ACL entry); gone when WSL restarts, or now with: rigz sbx kvm -r\n" "access"
        elif in_group_now; then
            printf "  ✅  %-10s member of the kvm group (permanent)\n" "access"
        else
            printf "  ✅  %-10s the device is open to this user through its mode bits\n" "access"
        fi
        return 0
    fi
    printf "  ❌  %-10s %s cannot open %s\n" "access" "$KVM_USER" "$KVM_DEVICE"
    if in_group_file; then
        echo "      You are in the kvm group, but this shell was started before that: open a new shell (under WSL: wsl --shutdown)."
    else
        echo "      Temporary, until WSL restarts:  rigz sbx kvm -g"
        echo "      Permanent:                      sudo usermod -aG kvm \"\$USER\"  (then a new shell)"
    fi
    return 1
}

# run_sudo <command...>: run as root through rigz, or print the command and exit 3 when nobody
# can type the password.
run_sudo() {
    local rc=0
    if [[ "$dry_run" -eq 1 ]]; then
        printf 'sudo %s\n' "$*"
        return 0
    fi
    run_elevated "$@" || rc=$?
    if [[ "$rc" -eq 3 ]]; then
        echo "  ℹ️   sudo needs a terminal to ask for your password. Run this in your own terminal:" >&2
        printf '        sudo %s\n' "$*" >&2
        exit 3
    fi
    return "$rc"
}

need_device() {
    if [[ ! -e "$KVM_DEVICE" ]]; then
        printf "  ❌  %s does not exist\n" "$KVM_DEVICE" >&2
        missing_device_hint >&2
        exit 1
    fi
}

need_setfacl() {
    command -v setfacl &>/dev/null && return 0
    echo "  ❌  setfacl is missing: sudo apt install acl" >&2
    exit 1
}

do_grant() {
    need_device
    if [[ "$dry_run" -eq 0 ]] && has_access; then
        echo "  ✅  $KVM_USER can already use $KVM_DEVICE (rigz sbx kvm shows how)"
        return 0
    fi
    need_setfacl
    echo "==> Granting $KVM_USER access to $KVM_DEVICE until WSL restarts..."
    run_sudo setfacl -m "u:$KVM_USER:rw" "$KVM_DEVICE"
    [[ "$dry_run" -eq 1 ]] && return 0
    # Verify the result, not the exit code.
    if ! has_access; then
        echo "  ❌  setfacl ran, but $KVM_USER still cannot open $KVM_DEVICE" >&2
        return 1
    fi
    echo "  ✅  Granted. Every process that runs as you can now use KVM; nothing else changed."
    echo "  ℹ️   Remove it with: rigz sbx kvm -r   Check the sandbox with: rigz sbx doctor"
}

do_revoke() {
    need_device
    if [[ "$dry_run" -eq 0 ]] && ! acl_grant; then
        echo "  ℹ️   No temporary grant for $KVM_USER on $KVM_DEVICE"
        if has_access; then
            echo "      Access comes from elsewhere (rigz sbx kvm shows how); a group membership is removed with: sudo gpasswd -d \"\$USER\" kvm"
        fi
        return 0
    fi
    need_setfacl
    echo "==> Removing the temporary grant for $KVM_USER on $KVM_DEVICE..."
    run_sudo setfacl -x "u:$KVM_USER" "$KVM_DEVICE"
    [[ "$dry_run" -eq 1 ]] && return 0
    if acl_grant; then
        echo "  ❌  setfacl ran, but the grant is still there" >&2
        return 1
    fi
    echo "  ✅  Removed"
    if has_access; then
        echo "  ℹ️   $KVM_USER can still use $KVM_DEVICE through another way (rigz sbx kvm shows how)"
    fi
}

case "$action" in
    check) do_check ;;
    grant) do_grant ;;
    revoke) do_revoke ;;
esac
