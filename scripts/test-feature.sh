#!/usr/bin/env bash
# scripts/test-feature.sh: the dev container Feature for real, in two throwaway containers. It
# needs Docker and Go, takes some minutes, and changes nothing outside the containers.
#
#   1. An image with a user (the base image of dev containers): the Feature installs the binary
#      of this checkout, runs the bootstrap and rigz setup as that user, without sudo, and
#      rigz doctor then finds no fault in the modules of the Feature.
#   2. An image with root only: the binary is installed, no setup runs, and the Feature says how
#      to give the container a user.
#   3. An overlay: the build adds none, because only a person can approve one. It records the
#      origin, and the notice says the command to run until the list of rigz has that origin.
#      A value that is no folder and no git address stops the build.
#   4. The Feature rigz-agents: the folder of each agent belongs to the user, the folder in the
#      home folder is a link to it, and what was in the home folder before is kept.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
command -v docker >/dev/null || { echo "test-feature: Docker is missing." >&2; exit 1; }
arch="$(docker version --format '{{.Server.Arch}}')"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
(cd "$ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -o "$work/rigz" ./cmd/rigz)
cp -R "$ROOT/features/src/rigz" "$work/feature"
modules="$(jq -r '.options.modules.default' "$ROOT/features/src/rigz/devcontainer-feature.json")"
failed=0

echo "== 1. an image with a user"
# The user has no sudo here: the Feature must not need one.
out="$(docker run --rm -v "$work":/in:ro mcr.microsoft.com/devcontainers/base:ubuntu bash -c '
    rm -f /etc/sudoers.d/vscode
    _REMOTE_USER=vscode _REMOTE_USER_HOME=/home/vscode RIGZ_FEATURE_BINARY=/in/rigz bash /in/feature/install.sh || exit 90
    su vscode -s /bin/bash -c "cd && eval \"\$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)\" && PATH=\$HOME/.local/bin:\$PATH rigz doctor '"$modules"'"; echo "doctor-rc=$?"' 2>&1)" || true
printf '%s\n' "$out" | grep -E '^  (✅|⚠️)|❌|checked|rigz feature:' || true
rc="$(sed -n 's/^doctor-rc=//p' <<<"$out" | tail -n 1)"
if [[ "$rc" != 0 && "$rc" != 3 ]] || grep -q '^  ❌' <<<"$out"; then
    echo "test-feature: 1 failed (rigz doctor ended with ${rc:-nothing})" >&2
    failed=1
fi

echo "== 2. an image with root only"
out="$(docker run --rm -v "$work":/in:ro ubuntu:24.04 bash -c '
    _REMOTE_USER=root RIGZ_FEATURE_BINARY=/in/rigz bash /in/feature/install.sh; echo "install-rc=$?"; rigz --version | head -n 1; ls /home/linuxbrew 2>/dev/null | wc -l' 2>&1)" || true
printf '%s\n' "$out" | tail -n 12
if [[ "$out" != *"install-rc=0"* || "$out" != *"rigz does not run as root"* || "$out" != *'"remoteUser"'* ]]; then
    echo "test-feature: 2 failed" >&2
    failed=1
fi

echo "== 3. an overlay waits for the person"
out="$(docker run --rm -v "$work":/in:ro ubuntu:24.04 bash -c '
    _REMOTE_USER=root OVERLAY=/opt/kit-overlay RIGZ_FEATURE_BINARY=/in/rigz bash /in/feature/install.sh >/dev/null 2>&1; echo "install-rc=$?"
    echo "recorded=$(cat /usr/local/share/rigz-feature/overlay)"
    echo "before=$(/usr/local/share/rigz-feature/overlay-notice.sh)"
    mkdir -p "$HOME/.config/rigz"
    printf "{\"overlays\": [{\"origin\": \"/opt/kit-overlay\"}]}\n" > "$HOME/.config/rigz/overlays.json"
    echo "after=$(/usr/local/share/rigz-feature/overlay-notice.sh)"
    _REMOTE_USER=root RIGZ_FEATURE_BINARY=/in/rigz bash /in/feature/install.sh >/dev/null 2>&1
    echo "none=$(ls /usr/local/share/rigz-feature | tr "\n" " ")"
    _REMOTE_USER=root OVERLAY="/opt/x; touch /hit" RIGZ_FEATURE_BINARY=/in/rigz bash /in/feature/install.sh 2>&1 | tail -n 1; echo "bad-rc=${PIPESTATUS[0]}"
    _REMOTE_USER=root OVERLAY="--yes" RIGZ_FEATURE_BINARY=/in/rigz bash /in/feature/install.sh >/dev/null 2>&1; echo "flag-rc=$?"
    [ -e /hit ] && echo hit' 2>&1)" || true
printf '%s\n' "$out"
if [[ "$out" != *"install-rc=0"* || "$out" != *"recorded=/opt/kit-overlay"* \
    || "$out" != *"before=rigz: this container names an overlay"*"run: rigz overlay add /opt/kit-overlay && rigz setup"* \
    || "$(grep '^after=' <<<"$out")" != "after=" || "$out" != *"none=overlay-notice.sh "* \
    || "$out" != *"the option overlay must be a folder or a git address"* || "$out" != *"bad-rc=1"* || "$out" != *"flag-rc=1"* || "$out" == *hit ]]; then
    echo "test-feature: 3 failed" >&2
    failed=1
fi

echo "== 4. rigz-agents gives the folders of the agents to the user"
cp -R "$ROOT/features/src/rigz-agents" "$work/agents"
out="$(docker run --rm -v "$work":/in:ro mcr.microsoft.com/devcontainers/base:ubuntu bash -c '
    su vscode -s /bin/bash -c "mkdir -p ~/.claude/skills && echo kept > ~/.claude/skills/one"
    _REMOTE_USER=vscode _REMOTE_USER_HOME=/home/vscode bash /in/agents/install.sh; echo "install-rc=$?"
    su vscode -s /bin/bash -c "
        echo link=\$(readlink ~/.claude) \$(readlink ~/.codex) \$(readlink ~/.copilot) \$(readlink ~/.gemini)
        echo kept=\$(cat ~/.claude/skills/one)
        touch ~/.claude/a ~/.codex/a ~/.copilot/a ~/.gemini/a && echo writable=yes
        echo mode=\$(stat -c %a:%U /var/lib/rigz-agents/claude)"
    _REMOTE_USER=vscode _REMOTE_USER_HOME=/home/vscode bash /in/agents/install.sh >/dev/null; echo "again-rc=$?"
    _REMOTE_USER=nobody-here bash /in/agents/install.sh >/dev/null 2>&1; echo "nouser-rc=$?"' 2>&1)" || true
printf '%s\n' "$out"
if [[ "$out" != *"install-rc=0"* || "$out" != *"link=/var/lib/rigz-agents/claude /var/lib/rigz-agents/codex /var/lib/rigz-agents/copilot /var/lib/rigz-agents/agy"* \
    || "$out" != *"kept=kept"* || "$out" != *"writable=yes"* || "$out" != *"mode=700:vscode"* || "$out" != *"again-rc=0"* || "$out" != *"nouser-rc=1"* ]]; then
    echo "test-feature: 4 failed" >&2
    failed=1
fi

[[ "$failed" -eq 0 ]] && echo "test-feature: ok"
exit "$failed"
