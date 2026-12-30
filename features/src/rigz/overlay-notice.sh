#!/usr/bin/env bash
# overlay-notice.sh of the dev container Feature "rigz". The Feature names it as its
# postAttachCommand, so it runs as the user of the container each time a person attaches.
#
# It says one line as long as the overlay that devcontainer.json names is not added: an overlay
# is approved by a person, in a terminal, and the build of the image has nobody to ask. It
# changes nothing, and never fails the attach.
set -uo pipefail

wanted=/usr/local/share/rigz-feature/overlay
[ -r "$wanted" ] || exit 0
origin="$(head -n 1 "$wanted")"
[ -n "$origin" ] || exit 0
command -v rigz >/dev/null 2>&1 || exit 0

# The list of rigz holds the origin of each overlay as it was given.
list="${XDG_CONFIG_HOME:-$HOME/.config}/rigz/overlays.json"
if [ -r "$list" ] && grep -qF "\"$origin\"" "$list"; then
    exit 0
fi
echo "rigz: this container names an overlay, which waits for your approval. In a terminal, run: rigz overlay add $origin && rigz setup"
exit 0
