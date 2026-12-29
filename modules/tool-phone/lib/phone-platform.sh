# shellcheck shell=bash
# modules/tool-phone/lib/phone-platform.sh — the parts of `rigz tool phone` that differ per operating system.
#
# This file loads the part of this system: phone-platform.macos.sh or phone-platform.linux.sh.
# modules/tool-phone/phone.sh and modules/tool-phone/tests/test-phone.sh are the same on every system.
#
# phone.sh sources this file first, right after `set -euo pipefail`, and this file sources
# require-bash.sh before anything else: stock macOS bash 3.2 re-runs phone.sh under Homebrew
# bash from here, before any bash 4 syntax is read. This file is sourced at top level, so "$@"
# in require-bash.sh is still the arguments of phone.sh. This file and platform.sh must parse
# under bash 3.2; the part of a system is read only after the re-run.
#
# Contract (the part of every system defines all of these):
#   phone_platform_init           prepare PATH and the like; called after common.sh is sourced
#   phone_normalize_dest <path>   print the path as this system addresses it, no trailing slash
#   phone_dest_volume <path>      print the directory that must be a mounted volume for this
#                                 path, or nothing when the path is on no removable volume
#   phone_volume_mounted <dir>    exit 0 when <dir> is a mounted volume
#   phone_mount_hint <dir>        print how to mount that volume
#   phone_dest_example            print example destinations for help texts and prompts
#
# RIGZ_PHONE_MNT_ROOT overrides where disks and drives are mounted (tests).

# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

case "$(platform_os)" in
    macos)
        # shellcheck source=modules/tool-phone/lib/phone-platform.macos.sh
        source "$RIGZ_ROOT/modules/tool-phone/lib/phone-platform.macos.sh"
        ;;
    linux)
        # shellcheck source=modules/tool-phone/lib/phone-platform.linux.sh
        source "$RIGZ_ROOT/modules/tool-phone/lib/phone-platform.linux.sh"
        ;;
    *)
        echo "error: rigz tool phone has no part for this system" >&2
        exit 1
        ;;
esac
