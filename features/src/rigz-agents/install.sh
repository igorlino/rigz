#!/usr/bin/env bash
# install.sh of the dev container Feature "rigz-agents". The tool that builds the image runs it
# as root, with the user of the container as _REMOTE_USER and _REMOTE_USER_HOME.
#
# The Feature mounts one volume for each agent below /var/lib/rigz-agents, and names that folder
# to the agent (CLAUDE_CONFIG_DIR, CODEX_HOME, COPILOT_HOME). A new volume takes the content and
# the owner of the folder of the image, so this script makes each folder and gives it to the
# user of the container: without that, the volume belongs to root and the agent cannot write.
#
# The folder of the agent in the home folder (~/.claude, ~/.codex, ~/.copilot, and ~/.gemini for
# Antigravity) becomes a link to the folder of the volume. Antigravity has no variable for its
# folder, and keeps its sign-in in a file there when the container has no keyring; the link is
# what brings it into the volume. What another Feature wrote there before, such as the settings and
# the skills that rigz setup installs, moves into the folder first, and what is written there
# later goes through the link. So one folder holds the sign-in, the settings and the skills.
set -euo pipefail

STATE=/var/lib/rigz-agents
user="${_REMOTE_USER:-root}"

say() { printf 'rigz-agents feature: %s\n' "$*"; }
fail() { printf 'rigz-agents feature: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || fail "the Feature is installed as root, by the tool that builds the image."
id "$user" >/dev/null 2>&1 || fail "the user \"$user\" of the container does not exist yet. Put the Feature that creates it before this one."
home="${_REMOTE_USER_HOME:-$(getent passwd "$user" | cut -d: -f6)}"
[ -n "$home" ] && [ -d "$home" ] || fail "the home folder of \"$user\" is missing."
group="$(id -gn "$user")"

for agent in claude codex copilot agy; do
    dir="$STATE/$agent"
    link="$home/.$agent"
    [ "$agent" = agy ] && link="$home/.gemini"
    mkdir -p "$dir"
    if [ -d "$link" ] && [ ! -L "$link" ]; then
        # What is in the home folder already moves into the folder of the volume.
        cp -a "$link/." "$dir/"
        rm -rf "$link"
    fi
    if [ -L "$link" ] || [ ! -e "$link" ]; then
        ln -sfn "$dir" "$link"
        chown -h "$user:$group" "$link"
    else
        say "$link is a file, so it stays; the agent reads $dir."
    fi
    chown -R "$user:$group" "$dir"
    chmod 700 "$dir"
done
say "the folders of claude, codex, copilot and agy are in $STATE, for the user $user."
