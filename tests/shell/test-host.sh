#!/usr/bin/env bash
# shellcheck disable=SC2015  # "cond && ok || bad": ok always succeeds
# What a machine has beyond its system: a Windows host (WSL2) and a desktop. A module or a command
# that needs one says so in "host" of its manifest. On a server, in a container and on a CI runner
# the module is disabled with the reason, and the command ends with 4.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# shellcheck source=tests/shell/rigz-bin.sh
source "$ROOT/tests/shell/rigz-bin.sh"
rigz_test_bin "$tmp"
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
export HOME="$tmp/home"
mkdir -p "$HOME"
unset DISPLAY WAYLAND_DISPLAY WSL_DISTRO_NAME WSL_INTEROP RIGZ_PLATFORM_DESKTOP

# A Linux that is a server: no Windows host, no desktop.
server() { RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 RIGZ_PLATFORM_DESKTOP=0 "$@"; }
# WSL2: a Windows host, and with it a desktop.
wsl() { RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1 "$@"; }

# 1. The modules of WSL2 and of the desktop are disabled on a server, each with its reason.
list="$(server "$RIGZ" module list 2>&1)" || true
row() { grep -E "^$1 " <<<"$list" || true; }
if [[ "$(row tool-wsl)" == *"disabled: needs a Windows host (WSL2)"* && "$(row tool-docker)" == *"disabled: needs a Windows host"* \
    && "$(row tool-vscode)" == *"disabled: needs a desktop"* && "$(row tool-chrome)" == *"disabled: needs a desktop"* \
    && "$(row tool-ghostty)" == *"disabled: needs a desktop"* ]]; then
    ok "1. on a server the modules of WSL2 and of the desktop are disabled, each with its reason"
else
    bad "1. server" "$(grep -E '^tool-(wsl|docker|vscode|chrome|ghostty) ' <<<"$list")"
fi

# 2. The modules that a server needs stay: the shell, git, the agents, the skills, the audit.
missing=""
for id in core tool-git tool-omz ai-launchers ai-skills sec-audit apps; do
    [[ "$(row "$id")" == *" enabled"* ]] || missing+=" $id"
done
[[ -z "$missing" ]] && ok "2. the shell, git, the agents, the skills, the audit and the packages stay enabled" || bad "2. disabled on a server:" "$missing"

# 3. On WSL2 all of them are enabled.
list="$(wsl "$RIGZ" module list 2>&1)" || true
missing=""
for id in tool-wsl tool-docker tool-vscode tool-chrome tool-ghostty; do
    [[ "$(row "$id")" == *" enabled"* ]] || missing+=" $id"
done
[[ -z "$missing" ]] && ok "3. on WSL2 the same modules are enabled" || bad "3. disabled on WSL2:" "$missing"

# 4. A command that needs a desktop ends with 4 and says why; the rest of its module works.
out="$(server "$RIGZ" apps list 2>&1)" && rc=0 || rc=$?
path="$(server "$RIGZ" apps bundle -p 2>/dev/null)" && prc=0 || prc=$?
if [[ "$rc" -eq 4 && "$out" == *"needs a desktop, and this machine has none"* && "$prc" -eq 0 && "$path" == */Brewfile.linux ]]; then
    ok "4. rigz apps list ends with 4 without a desktop, and rigz apps bundle still works"
else
    bad "4. command" "rc=$rc out=$out | prc=$prc path=$path"
fi

# 5. A command of a disabled module names the module and the reason.
out="$(server "$RIGZ" tool wsl 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"tool-wsl"* && "$out" == *"needs a Windows host"* ]]; then
    ok "5. a command of a module that needs a Windows host says so"
else
    bad "5. disabled module" "rc=$rc $out"
fi

# 6. The check of the apps passes on a machine without a desktop, and says why it has nothing to check.
out="$(server "$RIGZ" doctor apps 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"no desktop"* ]]; then
    ok "6. rigz doctor apps passes without a desktop and says that the catalog is not for this machine"
else
    bad "6. doctor apps" "rc=$rc ${out:0:400}"
fi

# 6b. The same on a Linux with a desktop of its own: the catalog of Linux holds the apps of a
# Windows host, and a Windows app that is missing there is no fault.
out="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 DISPLAY=:0 "$RIGZ" doctor apps 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"no Windows host"* ]]; then
    ok "6b. rigz doctor apps passes on a Linux desktop without a Windows host, and says why"
else
    bad "6b. doctor apps on a Linux desktop" "rc=$rc ${out:0:400}"
fi

# 6c. Setup installs the core apps of a Windows host only: without one it installs no app and says so.
out="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 DISPLAY=:0 "$RIGZ" setup -j apps 2>/dev/null)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"setup installs no app on this machine"* ]]; then
    ok "6c. rigz setup apps installs no app on a Linux desktop without a Windows host"
else
    bad "6c. setup apps on a Linux desktop" "rc=$rc ${out:0:400}"
fi

# 7. The scripts and the binary agree, and a display makes a desktop.
facts() { (platform_has_windows_host && printf 'windows '; platform_has_desktop && printf 'desktop'; true); }
a="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 facts)"
b="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 DISPLAY=:0 facts)"
c="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1 facts)"
d="$(RIGZ_PLATFORM_OS=macos facts)"
list="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 DISPLAY=:0 "$RIGZ" module list 2>&1)" || true
if [[ -z "$a" && "$b" == desktop && "$c" == "windows desktop" && "$d" == desktop \
    && "$(row tool-vscode)" == *" enabled"* && "$(row tool-wsl)" == *"needs a Windows host"* ]]; then
    ok "7. the library and the binary name the same facts, and a display is a desktop"
else
    bad "7. facts" "a=[$a] b=[$b] c=[$c] d=[$d] | $(row tool-vscode) | $(row tool-wsl)"
fi

# 8. A word that is no fact of a machine is a fault of the manifest.
mkdir -p "$tmp/mod/bad-host"
jq -n '{id: "bad-host", host: ["mainframe"]}' > "$tmp/mod/bad-host/module.json"
out="$("$RIGZ" module check "$tmp/mod/bad-host" 2>&1)" && rc=0 || rc=$?
[[ "$rc" -ne 0 && "$out" == *'"mainframe" is not a thing of a machine'* ]] && ok "8. rigz module check refuses an unknown word in \"host\"" || bad "8. check" "rc=$rc $out"

printf "host tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
