#!/usr/bin/env bash
# Tests for find_code_cli (lib/common.sh) and the hooks of tool-vscode that ask it: VS Code on
# the Windows host is found when the PATH of the WSL session is older than its install.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# winget installs VS Code for one user, below AppData\Local\Programs. The name has a space.
win="$tmp/win/Users/a user"
cli="$win/AppData/Local/Programs/Microsoft VS Code/bin/code"
mkdir -p "${cli%/*}" "$tmp/home" "$tmp/tools"
printf '#!/usr/bin/env bash\nexit 0\n' > "$cli"
chmod +x "$cli"
# jq alone from its folder: a code of this machine can be beside it.
ln -s "$(command -v jq)" "$tmp/tools/jq"
plain_path="/usr/bin:/bin:$tmp/tools"
# A machine of a person can have VS Code in a fixed place, which is found first.
fixed=0
for place in "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code" "/mnt/c/Program Files/Microsoft VS Code/bin/code" /usr/bin/code /bin/code; do
    [[ -x "$place" ]] && fixed=1
done

find_cli() {
    PATH="$plain_path" HOME="$tmp/home" WIN_USER_HOME="$win" bash -c 'source "$RIGZ_LIB/common.sh"; find_code_cli' 2>&1
}

echo "find_code_cli"
out="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1 find_cli)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && ("$fixed" -eq 1 || "$out" == "$cli") ]]; then
    ok "1. VS Code of one Windows user is found when code is not on PATH"
else
    bad "1. user install on the Windows host" "rc=$rc $out"
fi

if [[ "$fixed" -eq 1 ]]; then
    ok "2. (not run: this machine has VS Code in a fixed place)"
else
    out="$(RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 find_cli)" && rc=0 || rc=$?
    if [[ "$rc" -ne 0 && -z "$out" ]]; then
        ok "2. without a Windows host the folder of a Windows user is not searched"
    else
        bad "2. Linux without a Windows host" "rc=$rc $out"
    fi
fi

mkdir -p "$tmp/bin"
cp "$cli" "$tmp/bin/code"
out="$(PATH="$tmp/bin:$plain_path" RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1 WIN_USER_HOME="$win" bash -c 'source "$RIGZ_LIB/common.sh"; find_code_cli')"
if [[ "$out" == "$tmp/bin/code" ]]; then ok "3. a code on PATH comes first"; else bad "3. code on PATH" "$out"; fi

# The three hooks ask the one function, so that none of them calls VS Code missing alone.
hits=""
for hook in check install configure; do
    grep -q 'find_code_cli' "$ROOT/modules/tool-vscode/hooks/$hook.sh" || hits+="$hook "
done
if [[ -z "$hits" ]]; then ok "4. the check, install and configure hooks ask find_code_cli"; else bad "4. hooks with a search of their own" "$hits"; fi

if platform_is_linux && [[ "$fixed" -eq 0 ]]; then
    out="$(PATH="$plain_path" HOME="$tmp/home" RIGZ_PLATFORM_WSL=1 WIN_USER_HOME="$win" bash "$ROOT/tests/shell/run-hook.sh" check tool-vscode 2>&1 || true)"
    if [[ "$out" != *"VS Code is not installed"* ]]; then
        ok "5. the check hook does not call a VS Code of the Windows host missing"
    else
        bad "5. check hook in a session that is older than the install" "$out"
    fi
    out="$(PATH="$plain_path" HOME="$tmp/home" RIGZ_PLATFORM_WSL=0 WIN_USER_HOME="$win" bash "$ROOT/tests/shell/run-hook.sh" check tool-vscode 2>&1 || true)"
    if [[ "$out" == *"ok: VS Code is not installed"* ]]; then
        ok "6. the check hook is ok on a machine without VS Code"
    else
        bad "6. check hook without VS Code" "$out"
    fi
fi

printf "vscode find tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
