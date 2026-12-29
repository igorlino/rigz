#!/usr/bin/env bash
# scripts/test-feature.sh: the dev container Feature for real, in two throwaway containers. It
# needs Docker and Go, takes some minutes, and changes nothing outside the containers.
#
#   1. An image with a user (the base image of dev containers): the Feature installs the binary
#      of this checkout, runs the bootstrap and rigz setup as that user, without sudo, and
#      rigz doctor then finds no fault in the modules of the Feature.
#   2. An image with root only: the binary is installed, no setup runs, and the Feature says how
#      to give the container a user.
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

[[ "$failed" -eq 0 ]] && echo "test-feature: ok"
exit "$failed"
