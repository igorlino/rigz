#!/usr/bin/env bash
# install.sh of the dev container Feature "rigz". The tool that builds the image runs it as root,
# with the options as VERSION, SETUP, MODULES and OVERLAY, and with the user of the container as
# _REMOTE_USER and _REMOTE_USER_HOME.
#
# rigz does not run as root. So the binary is installed here, as root, and everything else runs
# as the user of the container. An image that has root only gets no setup: this script says how
# to give it a user.
#
# An overlay is named here and approved by a person: rigz shows what an overlay brings and asks,
# and the build of an image has nobody to ask. So the build adds no overlay. It records the
# origin, and overlay-notice.sh says the one command to run each time a person attaches, until
# the overlay is there.
#
# RIGZ_FEATURE_BINARY names a rigz binary to install in place of a release; it is for the test
# of this Feature and for nothing else.
set -euo pipefail

VERSION="${VERSION:-latest}"
SETUP="${SETUP:-true}"
MODULES="${MODULES:-core tool-git tool-omz tool-node ai-launchers ai-skills}"
OVERLAY="${OVERLAY:-}"
REPO="igorlino/rigz"
SHARE=/usr/local/share/rigz-feature
user="${_REMOTE_USER:-}"

say() { printf 'rigz feature: %s\n' "$*"; }
fail() { printf 'rigz feature: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "the Feature is installed as root, by the tool that builds the image."
for word in $MODULES; do
    case "$word" in
        *[!a-z0-9-]*) fail "\"$word\" in the option modules is not the id of a module or a group." ;;
    esac
done
# One folder or one git address. It is printed in a command for a person to run, so it is no
# flag for rigz and has nothing that a shell reads as code.
case "$OVERLAY" in
    -* | *[!A-Za-z0-9@:/._+-]*) fail "the option overlay must be a folder or a git address: letters, digits and @ : / . _ + - only, and no - at the start." ;;
esac
case "$VERSION" in
    latest | [0-9]*.[0-9]*.[0-9]*) ;;
    *) fail "the option version is \"$VERSION\"; it must be a release such as 0.1.2, or latest." ;;
esac

# What the download and Homebrew need. Other package managers: install them in the image first.
if command -v apt-get >/dev/null 2>&1; then
    need=""
    for pair in curl:curl tar:tar git:git gcc:build-essential ps:procps file:file zsh:zsh; do
        command -v "${pair%%:*}" >/dev/null 2>&1 || need="$need ${pair##*:}"
    done
    [ -e /etc/ssl/certs/ca-certificates.crt ] || need="$need ca-certificates"
    if [ -n "$need" ]; then
        say "installing:$need"
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y >/dev/null
        # shellcheck disable=SC2086  # the words are the packages
        apt-get install -y --no-install-recommends $need >/dev/null
        rm -rf /var/lib/apt/lists/*
    fi
fi
for tool in curl tar; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is missing, and this image has no apt-get to install it."
done

if [ -n "${RIGZ_FEATURE_BINARY:-}" ]; then
    install -m 755 "$RIGZ_FEATURE_BINARY" /usr/local/bin/rigz
else
    case "$(dpkg --print-architecture 2>/dev/null || arch)" in
        amd64 | x86_64) arch=amd64 ;;
        arm64 | aarch64) arch=arm64 ;;
        *) fail "rigz has no release for this kind of processor." ;;
    esac
    if [ "$VERSION" = latest ]; then
        # The address that "latest" leads to ends with the tag of the release.
        latest="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")"
        VERSION="${latest##*/v}"
        case "$VERSION" in
            [0-9]*.[0-9]*.[0-9]*) ;;
            *) fail "the newest release of rigz could not be found." ;;
        esac
    fi
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    archive="rigz-$VERSION-linux-$arch.tar.gz"
    base="https://github.com/$REPO/releases/download/v$VERSION"
    say "installing rigz $VERSION ($arch)"
    curl -fsSL -o "$tmp/$archive" "$base/$archive"
    curl -fsSL -o "$tmp/checksums.txt" "$base/rigz-$VERSION-checksums.txt"
    # The archive is used only when its sha256 is the one of the release.
    want="$(awk -v f="$archive" '$2 == f { print $1 }' "$tmp/checksums.txt")"
    have="$(sha256sum "$tmp/$archive" | cut -d' ' -f1)"
    [ -n "$want" ] && [ "$want" = "$have" ] || fail "the sha256 of $archive is not the one of the release; nothing was installed."
    tar -xzf "$tmp/$archive" -C "$tmp" rigz
    install -m 755 "$tmp/rigz" /usr/local/bin/rigz
fi
say "installed $(/usr/local/bin/rigz --version 2>/dev/null | head -n 1)"

# The notice is the postAttachCommand of the Feature, so its file is there with and without an
# overlay; without the record of an origin it says nothing.
mkdir -p "$SHARE"
install -m 755 "$(dirname -- "${BASH_SOURCE[0]}")/overlay-notice.sh" "$SHARE/overlay-notice.sh"
rm -f "$SHARE/overlay"
if [ -n "$OVERLAY" ]; then
    printf '%s\n' "$OVERLAY" > "$SHARE/overlay"
    say "the overlay $OVERLAY is not added by the build: only you can approve what it brings. In a terminal of the container: rigz overlay add $OVERLAY && rigz setup"
fi

if [ "$SETUP" != true ]; then
    say "setup is off: only the binary is installed. Run later, as the user: rigz bootstrap${OVERLAY:+ -o $OVERLAY} $MODULES"
    exit 0
fi
if [ -z "$user" ] || [ "$user" = root ]; then
    cat >&2 <<'EOF'
rigz feature: the user of this container is root, and rigz does not run as root.
Only the binary is installed. Give the container a user, then build again:
  "features": { "ghcr.io/devcontainers/features/common-utils:2": {} },
  "remoteUser": "vscode"
EOF
    exit 0
fi
id "$user" >/dev/null 2>&1 || fail "the user \"$user\" of the container does not exist yet. Put the Feature that creates it before this one."

# Homebrew goes to /home/linuxbrew. With that folder in the hands of the user, its installer
# needs no root, so the user needs no sudo.
mkdir -p /home/linuxbrew
chown "$user" /home/linuxbrew

say "running the bootstrap as $user: $MODULES"
home="${_REMOTE_USER_HOME:-$(getent passwd "$user" | cut -d: -f6)}"
# shellcheck disable=SC2086  # the words are the arguments
su "$user" -s /bin/bash -c 'cd "$1" && shift && HOME="$PWD" NONINTERACTIVE=1 exec /usr/local/bin/rigz bootstrap "$@" </dev/null' rigz-feature "$home" $MODULES
say "done. Check the container with: rigz doctor"
