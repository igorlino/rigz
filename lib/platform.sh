# shellcheck shell=bash
# lib/platform.sh — the one place that asks which system this is.
#
# A script asks these functions and never calls uname itself, so that the words for a system
# are the same everywhere (the words of the `os` field: macos, linux) and a test can set them.
# WSL2 is linux; platform_is_wsl says that a Windows host is behind it.
#
# RIGZ_PLATFORM_OS (macos or linux), RIGZ_PLATFORM_ARCH (amd64 or arm64), RIGZ_PLATFORM_WSL
# and RIGZ_PLATFORM_DESKTOP (1 or 0) replace the probes, for tests only.
# This file must parse and run under bash 3.2: the bootstrap sources it.

# Prints macos or linux. Fails on any other system, with nothing printed.
platform_os() {
    if [ -n "${RIGZ_PLATFORM_OS:-}" ]; then
        printf '%s\n' "$RIGZ_PLATFORM_OS"
        return 0
    fi
    case "$(uname -s)" in
        Darwin) echo macos ;;
        Linux) echo linux ;;
        *) return 1 ;;
    esac
}

platform_is_macos() {
    [ "$(platform_os 2>/dev/null)" = macos ]
}

platform_is_linux() {
    [ "$(platform_os 2>/dev/null)" = linux ]
}

# True inside WSL: Linux with a Windows host.
platform_is_wsl() {
    if [ -n "${RIGZ_PLATFORM_WSL:-}" ]; then
        [ "$RIGZ_PLATFORM_WSL" = 1 ]
        return
    fi
    platform_is_linux || return 1
    [ -n "${WSL_DISTRO_NAME:-}" ] || [ -n "${WSL_INTEROP:-}" ] && return 0
    local version=""
    # Read first: grep -q on a file is safe, but /proc/version can be missing.
    [ -r /proc/version ] && version="$(cat /proc/version 2>/dev/null || true)"
    case "$version" in
        *[Mm]icrosoft* | *WSL*) return 0 ;;
    esac
    return 1
}

# True when a Windows host is behind this Linux: its programs can be called as *.exe. The word
# of the "host" field of a manifest is windows.
platform_has_windows_host() {
    platform_is_wsl
}

# True when the machine has a screen for apps with a window: macOS, WSL2 (the desktop of
# Windows), or a Linux with a display. A server, a container and a CI runner have none.
# RIGZ_PLATFORM_DESKTOP (1 or 0) replaces the probe, for tests only.
platform_has_desktop() {
    if [ -n "${RIGZ_PLATFORM_DESKTOP:-}" ]; then
        [ "$RIGZ_PLATFORM_DESKTOP" = 1 ]
        return
    fi
    platform_is_macos && return 0
    platform_is_wsl && return 0
    [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]
}

# Ends the script with 4 when no Windows host is there. $1 says what needs it, for the message.
require_windows_host() {
    platform_has_windows_host && return 0
    printf '  ❌  %s needs a Windows host (WSL2), and this machine has none.\n' "${1:-This}" >&2
    exit 4
}

# Prints amd64 or arm64, the words of Go and of the release archives. Fails on any other machine.
platform_arch() {
    if [ -n "${RIGZ_PLATFORM_ARCH:-}" ]; then
        printf '%s\n' "$RIGZ_PLATFORM_ARCH"
        return 0
    fi
    case "$(uname -m)" in
        x86_64 | amd64) echo amd64 ;;
        aarch64 | arm64) echo arm64 ;;
        *) return 1 ;;
    esac
}

# Prints the folder where a program keeps its cache when it follows the custom of the system:
# ~/Library/Caches on macOS, XDG_CACHE_HOME or ~/.cache on Linux.
platform_cache_home() {
    if platform_is_macos; then
        printf '%s\n' "$HOME/Library/Caches"
    else
        printf '%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}"
    fi
}

# Prints the folder where a program keeps its settings when it follows the custom of the system:
# XDG_CONFIG_HOME when set, else ~/Library/Application Support on macOS and ~/.config on Linux.
platform_config_home() {
    if [ -n "${XDG_CONFIG_HOME:-}" ]; then
        printf '%s\n' "$XDG_CONFIG_HOME"
    elif platform_is_macos; then
        printf '%s\n' "$HOME/Library/Application Support"
    else
        printf '%s\n' "$HOME/.config"
    fi
}
