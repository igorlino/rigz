#!/usr/bin/env bash
# Unit tests that span modules: the apps, the tools, setup, doctor and update
# Ensures work-specific domains are absent and core CLI flags work cleanly.

set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# The hooks of the modules run through this helper, the way rigz setup and rigz doctor run them.
HOOK="$ROOT/tests/shell/run-hook.sh"
# The apps group is run by the binary; its state goes to a folder of this test.
# shellcheck source=tests/shell/rigz-bin.sh
source "$ROOT/tests/shell/rigz-bin.sh"
rigz_dir="$(mktemp -d)"
rigz_test_bin "$rigz_dir"
# The modules whose checks cover the shell: rigz, its block and its shims, and the tools with shell lines.
SHELL_MODULES=(core ai-launchers tool-eza tool-lazygit tool-zoxide tool-omz)

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_linux; then
    printf "  ⏭ tool and apps tests, Linux part (skipped, needs Linux)\n"
    exit 0
fi

passed=0
failed=0

ok() {
    passed=$((passed + 1))
    printf "  ✔ %s\n" "$1"
}

bad() {
    failed=$((failed + 1))
    printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2
}

# 1. The private names are not listed here: a list of them, even split into parts, would
# publish them. scripts/check-names.sh (just names-check) does this check, from the local
# file .private-names.

# 2. Verify all 13 requested desktop apps are registered in modules/apps/data/apps.linux.json
expected_apps=(1password 1password-cli docker gitkraken notepadplusplus obsidian peazip powertoys spotify telegram twinkle-tray vscode windows-terminal)
missing_apps=()
for app in "${expected_apps[@]}"; do
    if ! jq -e --arg k "$app" 'any(.[]; .key == $k)' "$ROOT/modules/apps/data/apps.linux.json" >/dev/null; then
        missing_apps+=("$app")
    fi
done
if [[ ${#missing_apps[@]} -eq 0 ]]; then
    ok "2. all 13 curated desktop apps (including gitkraken, peazip, and windows-terminal) present in modules/apps/data/apps.linux.json"
else
    bad "2. missing apps in modules/apps/data/apps.linux.json" "${missing_apps[*]}"
fi

# 3. Verify `rigz apps list -C dev` filters by category
out="$("$RIGZ" apps list -C dev 2>&1)"
if [[ "$out" == *"windows-terminal"* && "$out" == *"vscode"* && "$out" != *"spotify"* ]]; then
    ok "3. rigz apps list -C dev filters developer apps accurately"
else
    bad "3. rigz apps list -C dev unexpected output" "$out"
fi

# 4. Verify `rigz apps install -k windows-terminal --dry-run --force` outputs winget.exe install
out="$("$RIGZ" apps install -k windows-terminal --dry-run --force 2>&1)"
if [[ "$out" == *"winget.exe install --exact --id Microsoft.WindowsTerminal"* ]]; then
    ok "4. rigz apps install -k windows-terminal --dry-run --force previews winget.exe install"
else
    bad "4. rigz apps install -k windows-terminal --dry-run --force failed" "$out"
fi

# 5. Verify `rigz apps install -k powertoys --dry-run --force` outputs winget.exe install
out="$("$RIGZ" apps install -k powertoys --dry-run --force 2>&1)"
if [[ "$out" == *"winget.exe install --exact --id Microsoft.PowerToys"* ]]; then
    ok "5. rigz apps install -k powertoys --dry-run --force previews winget.exe install"
else
    bad "5. rigz apps install -k powertoys --dry-run --force failed" "$out"
fi

# 6. Verify AI dashboard URLs print cleanly for Claude, Codex, and Antigravity
claude_url="$(bash "$ROOT/modules/ai-launchers/claude.sh" --print)"
codex_url="$(bash "$ROOT/modules/ai-launchers/codex.sh" --print)"
agy_url="$(bash "$ROOT/modules/ai-launchers/agy.sh" --print)"
if [[ "$claude_url" == "https://claude.ai/"* && "$codex_url" == "https://chatgpt.com/"* && "$agy_url" == "https://aistudio.google.com/"* ]]; then
    ok "6. Claude, Codex, and Antigravity usage scripts resolve non-work URLs"
else
    bad "6. AI usage URLs unexpected" "claude=$claude_url codex=$codex_url agy=$agy_url"
fi

# 7. Verify wsl.sh --check runs cleanly without modifying system defaults
out="$(WSL_LATEST_VERSION=offline bash "$ROOT/modules/tool-wsl/wsl.sh" --check 2>&1 || true)"
if [[ "$out" == *"Checking WSL2 / Ubuntu developer defaults"* && "$out" == *"wsl.conf"* ]]; then
    ok "7. modules/tool-wsl/wsl.sh --check inspects WSL2 / Ubuntu developer defaults cleanly"
else
    bad "7. modules/tool-wsl/wsl.sh --check failed" "$out"
fi

# 8. Verify modules/ai-skills/skills.sh installs and validates all 2 bundled skills in an isolated HOME.
# RIGZ_SETUP_SKIP_INSTALLS=1 skips the external skills, and no whole repository of the list is asked
# what it has, so the check reports that no skill of igorlino/agent-skills is installed: a warning
# with the same setting, and a fault without it, which rigz setup repairs.
tmp_home="$(mktemp -d)"
trap 'rm -rf "$tmp_home" "$rigz_dir"' EXIT
skills_install_out="$(HOME="$tmp_home" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" --install 2>&1)"
skills_check_out="$(HOME="$tmp_home" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" --check 2>&1)"
skills_fault_out="$(HOME="$tmp_home" bash "$ROOT/modules/ai-skills/skills.sh" --check 2>&1)" && skills_fault_rc=0 || skills_fault_rc=$?
if [[ "$skills_install_out" == *"Installed 2 skill(s) into ~/.agents/skills"* && "$skills_install_out" == *"igorlino/agent-skills"*"not asked for new skills (RIGZ_SETUP_SKIP_INSTALLS=1)"* \
    && "$skills_check_out" == *"⚠️  igorlino/agent-skills: no skill of the repository is installed"* && -f "$tmp_home/.agents/skills/rigz-cli/SKILL.md" \
    && "$skills_fault_rc" -eq 1 && "$skills_fault_out" == *"❌  igorlino/agent-skills: no skill of the repository is installed"* \
    && -L "$tmp_home/.claude/skills" && -f "$tmp_home/.claude/skills/rigz-cli/SKILL.md" && ! -e "$tmp_home/.codex/skills/rigz-cli" && ! -e "$tmp_home/.agents/skills/justfile-authoring" \
    && ! -e "$tmp_home/.agy/skills" && ! -e "$tmp_home/.agents/skills/feature-sync" && ! -e "$tmp_home/.agents/skills/biometric-1password" ]]; then
    ok "8. modules/ai-skills/skills.sh installs and verifies all 2 bundled skills in ~/.agents/skills, linked for Claude Code, with no Codex copy, and skips external skills on request"
else
    bad "8. modules/ai-skills/skills.sh failed" "install=$skills_install_out check=$skills_check_out fault(rc=$skills_fault_rc)=$skills_fault_out"
fi

# 8b. External skills install with the skills CLI into ~/.agents/skills only, with no prompt, and
# list, check, scope (-n) and uninstall cover them. A fake npx stands in for the network. The list
# names igorlino/agent-skills as a whole repository: asked what it has (--list), the fake names one
# skill, as the skills CLI prints it, and a skill that is known needs no second question. The
# other repositories of the list do not answer, so the install and the check both end with 1.
ext_home="$(mktemp -d)"; ext_bin="$(mktemp -d)"
cat > "$ext_bin/npx" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/npx.log"
[[ -t 0 ]] && echo "stdin-is-a-terminal" >> "$HOME/npx.log"
[[ "${FAKE_NPX_FAIL:-0}" == 1 ]] && { echo "network unreachable" >&2; exit 1; }
if [[ "$2" == skills && "$3" == remove ]]; then rm -rf "$HOME/.agents/skills/$4"; exit 0; fi
if [[ " $* " == *" --list "* ]]; then
    [[ "$4" == igorlino/agent-skills ]] && printf '◇  Available Skills\n│\n│    biometric-1password\n│\n│      Use when a secret is needed\n'
    exit 0
fi
name=""; prev=""
for a in "$@"; do [[ "$prev" == --skill ]] && name="$a"; prev="$a"; done
mkdir -p "$HOME/.agents/skills/$name"
printf -- '---\nname: %s\nmetadata:\n  version: "9.9.9"\n---\n' "$name" > "$HOME/.agents/skills/$name/SKILL.md"
FAKE
chmod +x "$ext_bin/npx"
ext_install="$(HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" --install 2>&1)" && ext_install_rc=0 || ext_install_rc=$?
ext_asked="$(grep -c -- '--list$' "$ext_home/npx.log" || true)"
ext_check="$(HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" --check 2>&1)" && ext_check_rc=0 || ext_check_rc=$?
ext_list="$(HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" --list -s biometric-1password 2>&1)"
: > "$ext_home/npx.log"
ext_one="$(HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" -i -s biometric-1password 2>&1)"
ext_one_log="$(cat "$ext_home/npx.log")"
ext_fail="$(HOME="$ext_home" PATH="$ext_bin:$PATH" FAKE_NPX_FAIL=1 bash "$ROOT/modules/ai-skills/skills.sh" -i -s biometric-1password 2>&1)" && ext_fail_rc=0 || ext_fail_rc=$?
# A skill that is gone is a fault of the check, as it was one of the install.
rm -rf "$ext_home/.agents/skills/biometric-1password"
ext_gone="$(HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" -c -s biometric-1password 2>&1)" && ext_gone_rc=0 || ext_gone_rc=$?
HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" -i -s biometric-1password >/dev/null 2>&1
ext_unknown_rc=0; HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" -i -s no-such-skill >/dev/null 2>&1 || ext_unknown_rc=$?
: > "$ext_home/npx.log"
HOME="$ext_home" PATH="$ext_bin:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" -u -s biometric-1password >/dev/null 2>&1
ext_un_log="$(cat "$ext_home/npx.log")"
if [[ "$ext_install" == *"biometric-1password"*"v9.9.9"*"<- igorlino/agent-skills"* && "$ext_asked" -ge 1 \
    && "$ext_install" == *"igorlino/gik: the skills CLI did not list the skills"* \
    && "$ext_install_rc" -eq 1 && "$ext_install" == *"igorlino/gik: no skill of the repository is installed"* \
    && "$ext_check_rc" -eq 1 && "$ext_check" == *"❌  igorlino/gik: no skill of the repository is installed"* \
    && "$ext_gone_rc" -eq 1 && "$ext_gone" == *"❌  biometric-1password: external skill from igorlino/agent-skills is not installed"* \
    && "$ext_one_log" == "-y skills add igorlino/agent-skills --skill biometric-1password -g -y -a universal" \
    && "$ext_one" != *"Installed 1 skill"* && "$ext_check" == *"biometric-1password"*"(external, from igorlino/agent-skills"* \
    && "$ext_list" == *"External skills"*"biometric-1password"*"9.9.9"*"ok"* && "$ext_list" != *"Bundled workstation skills"*"rigz-cli"* \
    && "$ext_fail_rc" -eq 1 && "$ext_fail" == *"could not be installed"*"network unreachable"* \
    && "$ext_unknown_rc" -ne 0 && -L "$ext_home/.claude/skills" && ! -e "$ext_home/.agents/skills/biometric-1password" \
    && "$ext_un_log" == "-y skills remove biometric-1password -g -y" ]]; then
    ok "8b. external skills install with npx skills add (-g -y -a universal, no terminal) and uninstall with npx skills remove, and list, check, -n and a failed install cover them"
else
    bad "8b. external skills failed" "uninstall log=$ext_un_log | install(rc=$ext_install_rc)=$ext_install | gone(rc=$ext_gone_rc)=$ext_gone | one=$ext_one | log=$ext_one_log | check=$ext_check | list=$ext_list | fail(rc=$ext_fail_rc)=$ext_fail | unknown_rc=$ext_unknown_rc"
fi
rm -rf "$ext_home" "$ext_bin"

# 8c. In WSL2 the PATH ends with the folders of Windows, and the npx of a Node.js for Windows
# installs into the home folder of Windows. Such an npx has node.exe beside it. It is never
# started: without an npx of Linux the install says that npx is missing and ends with 1, and
# with the Node.js of nvm, which is not on PATH yet, the npx of nvm installs the skill.
wsl_home="$(mktemp -d)"; wsl_win="$(mktemp -d)"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/windows-npx.log"\n' "$wsl_home" > "$wsl_win/npx"
: > "$wsl_win/node.exe"
chmod +x "$wsl_win/npx"
wsl_none="$(HOME="$wsl_home" NVM_DIR="$wsl_home/.nvm" RIGZ_PLATFORM_WSL=1 PATH="$wsl_win:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" --install 2>&1)" && wsl_none_rc=0 || wsl_none_rc=$?
mkdir -p "$wsl_home/.nvm/versions/node/v1.0.0/bin"
cat > "$wsl_home/.nvm/versions/node/v1.0.0/bin/npx" <<'FAKE'
#!/usr/bin/env bash
if [[ " $* " == *" --list "* ]]; then
    [[ "$4" == igorlino/agent-skills ]] && printf '◇  Available Skills\n│\n│    biometric-1password\n│\n'
    exit 0
fi
name=""; prev=""
for a in "$@"; do [[ "$prev" == --skill ]] && name="$a"; prev="$a"; done
mkdir -p "$HOME/.agents/skills/$name"
printf -- '---\nname: %s\nmetadata:\n  version: "9.9.9"\n---\n' "$name" > "$HOME/.agents/skills/$name/SKILL.md"
FAKE
chmod +x "$wsl_home/.nvm/versions/node/v1.0.0/bin/npx"
wsl_nvm="$(HOME="$wsl_home" NVM_DIR="$wsl_home/.nvm" RIGZ_PLATFORM_WSL=1 PATH="$wsl_win:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" --install 2>&1 || true)"
if [[ "$wsl_none_rc" -eq 1 && "$wsl_none" == *"igorlino/agent-skills: no skill of the repository is installed: npx is missing"* \
    && "$wsl_nvm" == *"biometric-1password"*"v9.9.9"*"<- igorlino/agent-skills"* && -f "$wsl_home/.agents/skills/biometric-1password/SKILL.md" \
    && ! -e "$wsl_home/windows-npx.log" ]]; then
    ok "8c. in WSL2 an npx of the Windows host is never started: the external skills install with the npx of nvm, or the install fails"
else
    bad "8c. npx of the Windows host" "none(rc=$wsl_none_rc)=$wsl_none | nvm=$wsl_nvm | windows log=$(cat "$wsl_home/windows-npx.log" 2>/dev/null || true)"
fi
rm -rf "$wsl_home" "$wsl_win"

# 8c. op-helpers account routing with several accounts. Under WSL op.exe reads its stdin, so this fake
# op drains it: a lookup inside the loop over accounts must not swallow the rest of the list. Both
# accounts have a "Private" vault, as built-in vaults do: routing then goes by the item, and refuses
# an item in both accounts, in none, or a lookup that failed, instead of guessing. FAIL_VAULT,
# FAIL_ITEM and THIRD make the fake fail a lookup or sign in a third account.
route_bin="$(mktemp -d)"; route_tools="$(mktemp -d)"
cat > "$route_bin/op" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOME/op.log"
acct=""; vault=""; prev=""; json=0
for a in "$@"; do [[ "$prev" == --account ]] && acct="$a"; [[ "$prev" == --vault ]] && vault="$a"; [[ "$a" == --format=json ]] && json=1; prev="$a"; done
case "$1" in
  account) printf 'URL                 EMAIL\r\none.example.com     a@example.com\r\ntwo.example.com     b@example.com\r\n'
           [[ -n "${THIRD:-}" ]] && printf 'three.example.com   c@example.com\r\n'
           exit 0 ;;
  vault) cat > /dev/null
         [[ "$acct" == "${FAIL_VAULT:-}" ]] && { echo "[ERROR] authorization timeout" >&2; exit 1; }
         [[ "$acct" == "${EMPTY_VAULT:-}" ]] && exit 0   # empty at exit 0, as right after an unlock
         case "$acct" in
           one.example.com) names=("Private" "Shared Infra" "Two  Spaces") ;;
           two.example.com) names=("Private" "OnlyInTwo") ;;
           three.example.com) names=("Private" "OnlyInTwo") ;;
         esac
         if [[ "$json" == 1 ]]; then
           sep=""; printf '['; for n in "${names[@]}"; do printf '%s{"id":"id-%s","name":"%s"}' "$sep" "${n// /}" "$n"; sep=","; done; printf ']\n'
         else
           printf 'ID              NAME\r\n'; for n in "${names[@]}"; do printf '%-16s%-20s\r\n' "id-${n// /}" "$n"; done
         fi ;;
  item) cat > /dev/null
        [[ "$acct" == "${FAIL_ITEM:-}" ]] && { echo '[ERROR] More than one item matches "x"' >&2; exit 1; }
        case "$acct/$vault/$3" in
          two.example.com/Private/OnlyTwoItem|one.example.com/Private/BothItem|two.example.com/Private/BothItem) echo '{"fields":[{"value":"s3cret"}]}' ;;
          *) echo "[ERROR] \"$3\" isn't an item in the \"$vault\" vault" >&2; exit 1 ;;
        esac ;;
  *) exit 1 ;;
esac
FAKE
chmod +x "$route_bin/op"
# A PATH without jq, for the table branch: only the tools the library and the fake use.
for tool in bash awk grep tr head cat mkdir mv chmod dirname env wc sed sort paste timeout; do
    command -v "$tool" >/dev/null 2>&1 && ln -sf "$(command -v "$tool")" "$route_tools/$tool"   # macOS has no timeout
done
route() { HOME="$route_bin" XDG_CONFIG_HOME="$route_bin/.config" PATH="$route_bin:$PATH" bash -c 'set -euo pipefail; unset OP_ACCOUNT OP_ACCOUNT_FULL; . "$1"; op_resolve_account_for_vault "$2"' _ "$ROOT/lib/op-helpers.sh" "$1" 2>"$route_bin/err" </dev/null; }
calls() { awk -v w="$1" '$1 == w { n++ } END { print n + 0 }' "$route_bin/op.log"; }
reset_cache() { rm -f "$route_bin/.config/rigz/op-account-map.tsv"; }
mkdir -p "$route_bin/.config/rigz"; printf 'Private\tone.example.com\n' > "$route_bin/.config/rigz/op-vault-map.tsv"   # a stale first-match entry
r1_rc=0; r1="$(route 'op://OnlyInTwo/x/y')" || r1_rc=$?
: > "$route_bin/op.log"; r2_rc=0; r2="$(route 'op://Private/OnlyTwoItem/password')" || r2_rc=$?; r2_items=$(calls item)
: > "$route_bin/op.log"; r3="$(route 'op://Private/OnlyTwoItem/password')" || true; r3_calls=$(( $(calls vault) + $(calls item) ))
r4_rc=0; r4="$(route 'op://Private/BothItem/password')" || r4_rc=$?; r4_err="$(cat "$route_bin/err")"
r5_rc=0; route 'op://Private/NowhereItem/password' >/dev/null || r5_rc=$?; r5_err="$(cat "$route_bin/err")"
r6_rc=0; route 'Private' >/dev/null || r6_rc=$?; r6_err="$(cat "$route_bin/err")"
printf '# op:// refs below, see docs/x\nX=1 # see op://Docs/Readme/url\nA=op://Shared Infra/CI Token/token\n' > "$route_bin/env"; r7="$(route "$route_bin/env")" || true
printf 'B=op://Private/OnlyTwoItem/password\n' > "$route_bin/env2"; r8="$(route "$route_bin/env2")" || true
r9="$(HOME="$route_bin" PATH="$route_bin:$PATH" OP_ACCOUNT=chosen.example.com bash -c '. "$1"; op_resolve_account_for_vault "op://Private/BothItem/x"' _ "$ROOT/lib/op-helpers.sh" 2>/dev/null)" || true
cache_mode="$(stat -c %a "$route_bin/.config/rigz/op-account-map.tsv" 2>/dev/null || stat -f %Lp "$route_bin/.config/rigz/op-account-map.tsv" 2>/dev/null || true)"
# A failed lookup is an error, and nothing is cached from it.
reset_cache; f1_rc=0; FAIL_VAULT=one.example.com route 'op://OnlyInTwo/x/y' >/dev/null || f1_rc=$?; f1_err="$(cat "$route_bin/err")"
f1_cached="$(grep -c . "$route_bin/.config/rigz/op-account-map.tsv" 2>/dev/null || true)"
reset_cache; f2_rc=0; FAIL_ITEM=one.example.com route 'op://Private/OnlyTwoItem/password' >/dev/null || f2_rc=$?; f2_err="$(cat "$route_bin/err")"
f2_cached="$(grep -c . "$route_bin/.config/rigz/op-account-map.tsv" 2>/dev/null || true)"
# An empty vault list at exit 0 is a failed lookup, not "no vault here".
reset_cache; e1_rc=0; EMPTY_VAULT=one.example.com route 'op://OnlyInTwo/x/y' >/dev/null || e1_rc=$?; e1_err="$(cat "$route_bin/err")"
e1_cached="$(grep -c . "$route_bin/.config/rigz/op-account-map.tsv" 2>/dev/null || true)"
reset_cache; e2="$(HOME="$route_bin" PATH="$route_bin:$route_tools" EMPTY_VAULT=one.example.com bash -c '. "$1"; op_resolve_account_for_vault "op://OnlyInTwo/x/y"; echo " rc=$?"' _ "$ROOT/lib/op-helpers.sh" 2>/dev/null </dev/null)" || true
# Signing in to another account asks again: it may have a vault of the same name.
reset_cache; route 'op://OnlyInTwo/x/y' >/dev/null || true
: > "$route_bin/op.log"; t1_rc=0; THIRD=1 route 'op://OnlyInTwo/x/y' >/dev/null || t1_rc=$?; t1_vault=$(calls vault); t1_err="$(cat "$route_bin/err")"
# The table branch, with no jq: CRLF lines and a vault name with a space.
reset_cache; nj="$(HOME="$route_bin" PATH="$route_bin:$route_tools" bash -c 'set -euo pipefail; unset OP_ACCOUNT OP_ACCOUNT_FULL; command -v jq >/dev/null && echo has-jq; . "$1"; op_resolve_account_for_vault "op://Shared Infra/x/y"; echo; op_resolve_account_for_vault "op://Private/OnlyTwoItem/p"; echo; op_resolve_account_for_vault "op://Two  Spaces/x/y"' _ "$ROOT/lib/op-helpers.sh" 2>/dev/null </dev/null)" || true
reset_cache; js="$(route 'op://Two  Spaces/x/y')" || true
# A shell without set -euo pipefail, as when the library is sourced into an interactive shell.
reset_cache; plain="$(HOME="$route_bin" PATH="$route_bin:$PATH" bash -c 'unset OP_ACCOUNT OP_ACCOUNT_FULL; . "$1"; op_resolve_account_for_vault "op://Private/OnlyTwoItem/p"; echo " rc=$?"; op_resolve_account_for_vault "op://Private/BothItem/p"; echo " rc=$?"' _ "$ROOT/lib/op-helpers.sh" 2>/dev/null </dev/null)" || true
# zsh, which the library header promises, when it is installed.
zsh_out="two.example.com rc=0"$'\n'" rc=2"
if command -v zsh >/dev/null 2>&1; then
    reset_cache; zsh_out="$(HOME="$route_bin" PATH="$route_bin:$PATH" zsh -c 'unset OP_ACCOUNT OP_ACCOUNT_FULL; . "$1"; op_resolve_account_for_vault "op://Private/OnlyTwoItem/p"; echo " rc=$?"; op_resolve_account_for_vault "op://Private/BothItem/p"; echo " rc=$?"' _ "$ROOT/lib/op-helpers.sh" 2>/dev/null </dev/null)" || true
fi
if [[ "$r1_rc" -eq 0 && "$r1" == two.example.com && "$r2_rc" -eq 0 && "$r2" == two.example.com && "$r2_items" -eq 2 && "$r3" == two.example.com && "$r3_calls" -eq 0 \
    && "$r4_rc" -eq 2 && -z "$r4" && "$r4_err" == *"item 'BothItem' exists in vault 'Private' of 2 accounts"* \
    && "$r5_rc" -eq 2 && "$r5_err" == *"no account has item 'NowhereItem'"* && "$r6_rc" -eq 2 && "$r6_err" == *"exists in 2 accounts"* \
    && "$r7" == one.example.com && "$r8" == two.example.com && "$r9" == chosen.example.com && "$cache_mode" == 600 \
    && "$f1_rc" -eq 2 && "$f1_err" == *"could not list the vaults of one.example.com"* && "${f1_cached:-0}" -eq 0 \
    && "$f2_rc" -eq 2 && "$f2_err" == *"could not look for item 'OnlyTwoItem' in one.example.com"* && "${f2_cached:-0}" -eq 0 \
    && "$e1_rc" -eq 2 && "$e1_err" == *"could not list the vaults of one.example.com"* && "${e1_cached:-0}" -eq 0 && "$e2" == " rc=2" \
    && "$t1_rc" -eq 2 && "$t1_vault" -eq 3 && "$t1_err" == *"no account has item 'x' in vault 'OnlyInTwo'"* \
    && "$nj" == $'one.example.com\ntwo.example.com\none.example.com' && "$js" == one.example.com \
    && "$plain" == "two.example.com rc=0"$'\n'" rc=2" && "$zsh_out" == "two.example.com rc=0"$'\n'" rc=2" ]]; then
    ok "8c. op-helpers routes by vault, then by item; refuses an item in several accounts or none, and a failed lookup, without caching it; asks again after a new sign-in; works without jq and without set -e"
else
    bad "8c. op-helpers routing failed" "r1=$r1/$r1_rc r2=$r2/$r2_rc items=$r2_items r3=$r3 calls=$r3_calls r4=[$r4]/$r4_rc ($r4_err) r5=$r5_rc ($r5_err) r6=$r6_rc ($r6_err) r7=$r7 r8=$r8 r9=$r9 mode=$cache_mode | f1=$f1_rc cached=$f1_cached ($f1_err) | f2=$f2_rc ($f2_err) | t1=$t1_rc vault=$t1_vault ($t1_err) | f2cached=$f2_cached | e1=$e1_rc cached=$e1_cached ($e1_err) e2=[$e2] | nojq=[$nj] js=$js | plain=[$plain] | zsh=[$zsh_out]"
fi
rm -rf "$route_bin" "$route_tools"

# 9. Verify modules/tool-op/op.sh multi-account vault auto-routing, -V byte-length verify, and -e op run without OP_ACCOUNT
# The real ~/.local/bin is left off PATH in the tests that run setup.sh or doctor.sh, so a rigz
# installed on the machine running the tests cannot collide with the shim a test registers in its
# own home.
CLEAN_PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -vxF "$HOME/.local/bin" | paste -sd: -)"
# setup and doctor need rigz on PATH: the startup block and every shim run it by name, and doctor
# asks it which shell files load. This stand-in answers like the binary; tests/shell/test-shell-setup.sh
# and test-rigz-run.sh cover the real one.
rigz_stub_dir="$(mktemp -d)"
cat > "$rigz_stub_dir/rigz" <<'RIGZSTUB'
#!/bin/sh
if [ "$1 $2 $3" = "shell init zsh" ]; then
    if [ -n "$RIGZ_STUB_LEFT_OUT" ]; then echo "# rigz: core left out: it does not parse (zsh -n); run: rigz doctor"; exit 0; fi
    echo "[[ -r '/stand-in/core.zsh' ]] && source '/stand-in/core.zsh'"
fi
exit 0
RIGZSTUB
chmod +x "$rigz_stub_dir/rigz"
trap 'rm -rf "$tmp_home" "$rigz_stub_dir" "$rigz_dir"' EXIT
# The check of the core module names each tool that every script needs. A machine that runs the
# tests can be without some of them, so each gets a stand-in, after the real one on PATH.
mkdir -p "$rigz_stub_dir/fallback"
for tool_name in just jq rumdl shellcheck op docker go git gh; do
    printf '#!/usr/bin/env bash\necho "stand-in for %s"\n' "$tool_name" > "$rigz_stub_dir/fallback/$tool_name"
    chmod +x "$rigz_stub_dir/fallback/$tool_name"
done
CLEAN_PATH="$rigz_stub_dir:$CLEAN_PATH:$rigz_stub_dir/fallback"
stub_bin="$tmp_home/bin"
mkdir -p "$stub_bin"
cat > "$stub_bin/op" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    --version)
        echo "2.30.0"
        ;;
    account)
        cat <<'ACCTS'
URL                        EMAIL                   USER ID
personal.1password.com     dev1@example.com        UUID1
family.1password.com       dev2@example.com        UUID2
ACCTS
        ;;
    vault)
        if [[ "$*" == *"personal.1password.com"* ]]; then
            echo '[{"id":"v1","name":"Personal"}]'
        elif [[ "$*" == *"family.1password.com"* ]]; then
            echo '[{"id":"v2","name":"Private"}]'
        fi
        ;;
    whoami)
        exit 0
        ;;
    read)
        if [[ "$*" == *"--account family.1password.com"* && "$*" == *"op://Private/OpenAI/credential"* ]]; then
            printf "sk-test-secret-12345"
            exit 0
        fi
        exit 1
        ;;
    run)
        # Verify auto-routed account is personal.1password.com for .op.refs with op://Personal/...
        if [[ "$*" == *"--account personal.1password.com"* ]]; then
            shift
            while [[ $# -gt 0 && "$1" != "--" ]]; do shift; done
            [[ "${1:-}" == "--" ]] && shift
            MY_INJECTED_ACCOUNT="personal.1password.com" exec "$@"
        fi
        exit 1
        ;;
esac
EOF
chmod +x "$stub_bin/op"

verify_out="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" OP_ACCOUNT="" OP_ACCOUNT_FULL="" bash "$ROOT/modules/tool-op/op.sh" -V 'op://Private/OpenAI/credential' 2>&1)"
if [[ "$verify_out" == *"Verified op://Private/OpenAI/credential (20 bytes, account: family.1password.com)"* && "$verify_out" != *"sk-test-secret"* ]]; then
    ok "9. modules/tool-op/op.sh -V auto-routes across 2 1Password accounts by vault name and prints byte-length only"
else
    bad "9. modules/tool-op/op.sh -V multi-account routing failed" "$verify_out"
fi

printf 'GITHUB_TOKEN=op://Personal/GitHub/token\n' > "$tmp_home/.op.refs"
exec_out="$(cd "$tmp_home" && HOME="$tmp_home" PATH="$stub_bin:$PATH" OP_ACCOUNT="" OP_ACCOUNT_FULL="" bash "$ROOT/modules/tool-op/op.sh" -e -f "$tmp_home/.op.refs" -- printenv MY_INJECTED_ACCOUNT 2>&1)"
# The routing notice goes to stderr, which this capture merges; the command's own output is the last line.
if [[ "$(tail -n 1 <<<"$exec_out")" == "personal.1password.com" ]]; then
    ok "10. modules/tool-op/op.sh -e auto-routes op run to the account owning the vault in .op.refs"
else
    bad "10. modules/tool-op/op.sh -e multi-account op run failed" "$exec_out"
fi

# 11. Verify wsl.sh --apply writes wsl.conf (with metadata/systemd/interop, preserving [user]) and browser opener shim
fake_wsl_conf="$tmp_home/wsl.conf"
printf '[user]\ndefault=devuser\n' > "$fake_wsl_conf"
wsl_apply_out="$(HOME="$tmp_home" WSL_CONF_PATH="$fake_wsl_conf" ZSHRC="$tmp_home/.zshrc.wsl-test" bash "$ROOT/modules/tool-wsl/wsl.sh" --apply 2>&1)"
if [[ "$wsl_apply_out" == *"Installed browser opener shim"* && -x "$tmp_home/.local/bin/open" && -f "$fake_wsl_conf" ]] \
    && grep -q 'default=devuser' "$fake_wsl_conf" && grep -q 'systemd=true' "$fake_wsl_conf" && grep -q 'options="metadata,umask=22,fmask=11"' "$fake_wsl_conf"; then
    ok "11. modules/tool-wsl/wsl.sh --apply configures wsl.conf (preserving [user], adding systemd, interop, metadata) and installs ~/.local/bin/open shim"
else
    bad "11. modules/tool-wsl/wsl.sh --apply failed" "$wsl_apply_out"
fi

# 11b. Verify rigz apps install -k vscode runs vscode-remote-wsl hook
fake_apps="$tmp_home/Applications"
mkdir -p "$fake_apps"
touch "$fake_apps/Code.exe"
mock_code_wsl="$stub_bin/code"
cat > "$mock_code_wsl" <<'EOF'
#!/usr/bin/env bash
[[ "$1" == "--list-extensions" ]] && echo "ms-vscode-remote.remote-wsl"
exit 0
EOF
chmod +x "$mock_code_wsl"
vscode_hook_out="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps install -k vscode 2>&1)"
if [[ "$vscode_hook_out" == *"Ensured VS Code Remote-WSL extension"* ]]; then
    ok "11b. rigz apps install -k vscode runs the vscode-remote-wsl post-install hook"
else
    bad "11b. rigz apps install -k vscode hook failed" "$vscode_hook_out"
fi
rm -f "$mock_code_wsl" "$tmp_home/.local/bin/open" "$tmp_home/.local/bin/xdg-open"

# 12. Verify node.sh -i -V <ver> -L configures ~/.zshrc NVM_DIR and installs/lists requested Node.js versions via nvm
mkdir -p "$tmp_home/.nvm"
cat > "$tmp_home/.nvm/nvm.sh" <<'EOF'
nvm() {
    case "$1" in
        --version) echo "0.40.1" ;;
        install) echo "nvm: installed $2" ;;
        use) echo "nvm: using $2" ;;
        alias) echo "nvm: alias $2 -> $3" ;;
        ls) echo "-> v22.14.0 (default)" ;;
    esac
}
EOF
node_out="$(HOME="$tmp_home" NVM_DIR="$tmp_home/.nvm" bash "$ROOT/modules/tool-node/node.sh" -i -V 22 -L 2>&1)"
if [[ "$node_out" == *"Added NVM_DIR and nvm.sh loader to ~/.zshrc"* && "$node_out" == *"nvm: installed 22"* && "$node_out" == *"v22.14.0"* ]] && grep -q 'NVM_DIR' "$tmp_home/.zshrc"; then
    ok "12. modules/tool-node/node.sh -i -V 22 -L configures ~/.zshrc NVM_DIR and installs/lists Node.js versions via nvm"
else
    bad "12. modules/tool-node/node.sh -i -V 22 -L failed" "$node_out"
fi

# 12b. nvm prints "N/A" and exits 3 for an alias it cannot resolve (the default alias is lts/* but the
# newest LTS is not installed yet). The check must not glue a fallback onto that output
# ("N/A<newline>none") and must report the active version as behind the remote LTS.
nvm_na_home="$(mktemp -d)"
mkdir -p "$nvm_na_home/.nvm"
cat > "$nvm_na_home/.nvm/nvm.sh" <<'EOF'
nvm() {
    case "$1" in
        --version) echo "0.40.1" ;;
        current) echo "v22.14.0" ;;
        version) echo "N/A"; return 3 ;;
        version-remote) echo "v22.15.0" ;;
    esac
}
EOF
node_na_out="$(HOME="$nvm_na_home" NVM_DIR="$nvm_na_home/.nvm" bash "$ROOT/modules/tool-node/node.sh" -c 2>&1 || true)"
if [[ "$node_na_out" == *"Node.js (v22.14.0) is behind latest remote LTS (v22.15.0)"* && "$node_na_out" != *"N/A"* && "$node_na_out" != *"No Node.js LTS version installed"* ]]; then
    ok "12b. modules/tool-node/node.sh -c reports a behind-LTS version when nvm cannot resolve the default or lts/* alias"
else
    bad "12b. modules/tool-node/node.sh -c mishandled unresolved nvm aliases" "$node_na_out"
fi
rm -rf "$nvm_na_home"

# 13. Verify omz.sh -i -c configures Oh My Zsh, Powerlevel10k, custom plugins, and ~/.zshrc
mkdir -p "$tmp_home/.oh-my-zsh/custom/themes/powerlevel10k" \
         "$tmp_home/.oh-my-zsh/custom/plugins/zsh-autosuggestions" \
         "$tmp_home/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting" \
         "$tmp_home/.oh-my-zsh/custom/plugins/zsh-autocomplete"
touch "$tmp_home/.oh-my-zsh/oh-my-zsh.sh"
omz_out="$(HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 bash "$ROOT/modules/tool-omz/omz.sh" -i -c 2>&1)"
if [[ "$omz_out" == *"Added Oh My Zsh, Powerlevel10k, and plugins bootstrap to ~/.zshrc"* && "$omz_out" == *"~/.zshrc sources oh-my-zsh.sh"* ]] && grep -q 'powerlevel10k/powerlevel10k' "$tmp_home/.zshrc"; then
    ok "13. modules/tool-omz/omz.sh -i -c configures Oh My Zsh, Powerlevel10k, custom plugins, and ~/.zshrc"
else
    bad "13. modules/tool-omz/omz.sh -i -c failed" "$omz_out"
fi

# 14. Verify audit.sh -s perms -j (including non-id_* private key detection), git.sh -g, and eza.sh -a -c
printf '#!/usr/bin/env bash\necho "eza v0.20.0"\n' > "$stub_bin/eza"
cat > "$stub_bin/lazygit" <<'LAZYGIT'
#!/usr/bin/env bash
# lazygit -cd prints its config folder. A stand-in that answered with the version made the tool
# script write its config to a folder of that name in the working directory.
if [[ "${1:-}" == "-cd" ]]; then echo "$HOME/.config/lazygit"; else echo "version=0.44.1"; fi
LAZYGIT
printf '#!/usr/bin/env bash\necho "zoxide 0.9.6"\n' > "$stub_bin/zoxide"
printf '#!/usr/bin/env bash\necho "0.56.3 (brew)"\n' > "$stub_bin/fzf"
chmod +x "$stub_bin/eza" "$stub_bin/lazygit" "$stub_bin/zoxide" "$stub_bin/fzf"
# Linux branch: hide ssh.exe (/mnt/*) so a WSL host does not take the core.sshCommand=ssh.exe path (covered in test-git.sh).
linux_path="$(tr ':' '\n' <<<"$PATH" | grep -v '^/mnt/' | paste -sd: -)"
git_setup_out="$(HOME="$tmp_home" PATH="$linux_path" bash "$ROOT/modules/tool-git/git.sh" -g 2>&1)"
printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAA=\n-----END OPENSSH PRIVATE KEY-----\n' > "$tmp_home/.ssh/custom_ed25519"
chmod 644 "$tmp_home/.ssh/custom_ed25519"
# audit.sh runs vscode.sh --check; a stub keeps it off the real Windows VS Code, whose WSL wrapper can hang downloading a server.
audit_code="$tmp_home/audit-code"
printf '#!/usr/bin/env bash\nexit 0\n' > "$audit_code"
chmod +x "$audit_code"
audit_bad_key_json="$(HOME="$tmp_home" VSCODE_BIN="$audit_code" bash "$ROOT/modules/sec-audit/audit.sh" -s perms -j 2>/dev/null || true)"
chmod 600 "$tmp_home/.ssh/custom_ed25519"
audit_json="$(HOME="$tmp_home" VSCODE_BIN="$audit_code" bash "$ROOT/modules/sec-audit/audit.sh" -s perms -j 2>/dev/null || true)"
eza_out="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" bash "$ROOT/modules/tool-eza/eza.sh" -a && HOME="$tmp_home" PATH="$stub_bin:$PATH" bash "$ROOT/modules/tool-eza/eza.sh" -c 2>&1)"
if echo "$audit_bad_key_json" | jq -e '.checks[] | select(.name == "perm:~/.ssh/custom_ed25519" and .status == "fail")' >/dev/null 2>&1 \
    && echo "$audit_json" | jq -e '.checks[] | select(.name == "perm:~/.ssh/custom_ed25519" and .status == "pass")' >/dev/null 2>&1 \
    && [[ -f "$tmp_home/.ssh/config" ]] && grep -q '2BUA8C4S2C.com.1password' "$tmp_home/.ssh/config" \
    && [[ "$eza_out" == *"~/.config/eza/aliases.zsh present"* ]]; then
    ok "14. audit.sh -s perms -j (flags non-id_* 0644 private key by header), git.sh -g (1Password SSH), and eza.sh -a/-c pass"
else
    bad "14. audit.sh -s / git.sh -g / eza.sh -c failed" "$audit_bad_key_json / $audit_json / $git_setup_out / $eza_out"
fi

# 14a. Verify sevenzip.sh extracts a password-protected archive from the caller's directory using RIGZ_7Z_PASSWORD
sz_dir="$(mktemp -d)"
sz_out="$(
    printf '#!/usr/bin/env bash\n[[ "$*" == *-ppw123* ]] || exit 2\nmkdir -p "${3#-o}" && echo hi > "${3#-o}/a.txt"\n' > "$stub_bin/7zz"
    chmod +x "$stub_bin/7zz"
    touch "$sz_dir/s.7z"
    cd "$sz_dir" && PATH="$stub_bin:$PATH" RIGZ_7Z_PASSWORD=pw123 bash "$ROOT/modules/tool-sevenzip/sevenzip.sh" -x s.7z -o out 2>&1
)"
sz_missing="$(cd "$sz_dir" && PATH="$stub_bin:$PATH" bash "$ROOT/modules/tool-sevenzip/sevenzip.sh" -x nope.7z 2>&1 || true)"
if [[ -f "$sz_dir/out/a.txt" && "$sz_out" == *"Extracted to out/"* && "$sz_missing" == *"Archive not found"* ]]; then
    ok "14a. sevenzip.sh -x extracts relative to the caller's directory with RIGZ_7Z_PASSWORD"
else
    bad "14a. sevenzip.sh -x failed" "$sz_out / $sz_missing"
fi
rm -rf "$sz_dir" "$stub_bin/7zz"

# 14b. Verify lazygit.sh and zoxide.sh configure ~/.zshrc idempotently and never overwrite a user lazygit config
lz_home="$(mktemp -d)"
lz_out="$(HOME="$lz_home" XDG_CONFIG_HOME="$lz_home/cfg" bash "$ROOT/modules/tool-lazygit/lazygit.sh" -a 2>&1; HOME="$lz_home" XDG_CONFIG_HOME="$lz_home/cfg" bash "$ROOT/modules/tool-lazygit/lazygit.sh" -a 2>&1)"
zo_out="$(HOME="$lz_home" bash "$ROOT/modules/tool-zoxide/zoxide.sh" -a 2>&1; HOME="$lz_home" bash "$ROOT/modules/tool-zoxide/zoxide.sh" -a 2>&1)"
mkdir -p "$lz_home/cfg2/lazygit"
printf 'gui:\n  theme: {}\n' > "$lz_home/cfg2/lazygit/config.yml"
HOME="$lz_home" XDG_CONFIG_HOME="$lz_home/cfg2" bash "$ROOT/modules/tool-lazygit/lazygit.sh" -a >/dev/null 2>&1
if [[ "$(grep -c "alias lg='lazygit'" "$lz_home/.zshrc")" == 1 ]] \
    && [[ "$(grep -c 'zoxide init zsh' "$lz_home/.zshrc")" == 1 ]] \
    && [[ "$(grep -c '_ZO_EXCLUDE_DIRS' "$lz_home/.zshrc")" == 1 ]] \
    && grep -q 'delta --dark --paging=never' "$lz_home/cfg/lazygit/config.yml" \
    && ! grep -q 'toolz' "$lz_home/cfg2/lazygit/config.yml" \
    && [[ "$lz_out" == *"already defined"* && "$zo_out" == *"already in ~/.zshrc"* ]]; then
    ok "14b. lazygit.sh -a and zoxide.sh -a are idempotent and keep a user lazygit config"
else
    bad "14b. lazygit.sh / zoxide.sh -a failed" "$lz_out / $zo_out / $(cat "$lz_home/.zshrc")"
fi
rm -rf "$lz_home"

# 15. Verify update.sh selective flags (-b with winget upgrade --all, -m with apt-get upgrade, -z, and -h)
cat > "$stub_bin/winget.exe" <<'EOF'
#!/usr/bin/env bash
echo "winget args: $*"
# The preview table answers the listing call only, not an upgrade by ID or `pin list`.
[[ -n "${WINGET_PREVIEW:-}" && "$*" != *--id* && "$*" != pin* ]] && echo "$WINGET_PREVIEW"
[[ -n "${WINGET_PINS:-}" && "$*" == "pin list"* ]] && echo "$WINGET_PINS"
# The non-elevated retry of a user-scope package succeeds.
if [[ -n "${WINGET_RETRY_OK:-}" && "$*" == *"--id $WINGET_RETRY_OK "* ]]; then
    printf 'Found Retried [%s] Version 2.44.0\nSuccessfully installed\n' "$WINGET_RETRY_OK"
fi
exit 0
EOF
chmod +x "$stub_bin/winget.exe"
cat > "$stub_bin/brew" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$stub_bin/brew"
cat > "$stub_bin/sudo" <<'EOF'
#!/usr/bin/env bash
# SUDO_NEEDS_PASSWORD: no cached credentials, so `sudo -n` fails.
[[ -n "${SUDO_NEEDS_PASSWORD:-}" && "${1:-}" == -n ]] && exit 1
echo "sudo args: $*"
echo "sudo args: $*" >> "${SUDO_LOG:-/dev/null}"
if [[ "$*" == *"apt-get upgrade"* ]]; then
    printf 'The following packages have been kept back:\n  libgbm1 mesa-vulkan-drivers\n7 upgraded\n'
    printf 'Unpacking curl (8.2) over (8.1) ...\nUnpacking libperl5.40:amd64 (5.40.7) over (5.40.6) ...\n'
fi
[[ "$*" == *"apt-get autoremove"* ]] && echo "Removing oldpkg (1.0) ..."
exit 0
EOF
chmod +x "$stub_bin/sudo"
cat > "$stub_bin/apt-get" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$stub_bin/apt-get"
# 15b. Interactive -b elevates via gsudo.exe; "Access is denied." with exit 0 is reported as a failure.
# `script` gives update.sh the TTY that the preview/elevation branch needs.
if command -v script >/dev/null 2>&1; then
    cat > "$stub_bin/gsudo.exe" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${GSUDO_DENY:-}" ]]; then echo "Access is denied."; exit 0; fi
echo "gsudo ran: $*"
# A batch of IDs arrives as an encoded PowerShell script: show it, and play winget for each ID.
if [[ "$*" == *"-EncodedCommand "* ]]; then
    batch="$(base64 -d <<<"${@: -1}" | iconv -f UTF-16LE -t UTF-8)"
    echo "gsudo batch: $(tr '\n' ' ' <<<"$batch")"
    for id in $(sed -nE "s/.* in @\((.*)\)\) .*/\1/p" <<<"$batch" | tr -d "'" | tr ',' ' '); do
        if [[ "$id" == "${GSUDO_REFUSES:-}" ]]; then echo "rigz-winget-exit $id -1978335146"; continue; fi
        printf 'Found App [%s] Version 1.1\nSuccessfully installed\ntz-winget-exit %s 0\n' "$id" "$id"
    done
fi
# GSUDO_OUTPUT: what the elevated winget printed (it exits 0 even when an installer failed).
[[ -n "${GSUDO_OUTPUT:-}" ]] && printf '%s\n' "$GSUDO_OUTPUT"
exit 0
EOF
    chmod +x "$stub_bin/gsudo.exe"
    # The colors of the commands are taken out: the cases read the words, whatever TERM is
    # (test-report.sh holds the colors).
    run_tty_update() {
        printf 'y\n' | HOME="$tmp_home" PATH="$stub_bin:$PATH" WINGET_BIN="$stub_bin/winget.exe" GSUDO_BIN="$stub_bin/gsudo.exe" \
            USER_APPLICATIONS_DIR="$tmp_home/no-apps" "$@" script -qec "bash '$HOOK' update apps" /dev/null 2>&1 | tr -d '\r' \
            | LC_ALL=C sed $'s/\033\\[[0-9;]*m//g' || true
    }
    deny_out="$(run_tty_update env GSUDO_DENY=1)"
    allow_out="$(run_tty_update env)"
    # 15c. running catalog apps with a pending upgrade are left out (tasklist.exe stub); the rest is
    #      upgraded by ID, in a terminal and without one. An unreadable table falls back to --all.
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "\\"Code.exe\\",\\"4242\\",\\"Console\\",\\"1\\",\\"1 K\\""\n' > "$stub_bin/tasklist.exe"
    chmod +x "$stub_bin/tasklist.exe"
    table="Name               Id                         Version Available Source
-------------------------------------------------------------------------
Visual Studio Code Microsoft.VisualStudioCode 1.0     1.1       winget
Spotify Music      Spotify.Spotify            1.0     1.1       winget
2 upgrades available."
    tty_out="$(run_tty_update env TASKLIST_BIN="$stub_bin/tasklist.exe" WINGET_PREVIEW="$table")"
    notty_out="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" WINGET_BIN="$stub_bin/winget.exe" USER_APPLICATIONS_DIR="$tmp_home/no-apps" \
        TASKLIST_BIN="$stub_bin/tasklist.exe" WINGET_PREVIEW="$table" bash "$HOOK" update apps 2>&1 </dev/null || true)"
    flat_out="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" WINGET_BIN="$stub_bin/winget.exe" USER_APPLICATIONS_DIR="$tmp_home/no-apps" \
        TASKLIST_BIN="$stub_bin/tasklist.exe" WINGET_PREVIEW="Microsoft.VisualStudioCode 1.1" bash "$HOOK" update apps 2>&1 </dev/null || true)"
    # 15g. RIGZ_APPS_AUTOCLOSE=1 closes them after the prompt and upgrades every ID in one elevated call; the
    #      terminal that may host this shell and an app that does not close stay out of the plan.
    ac_state="$tmp_home/ac-running"
    cat > "$stub_bin/tasklist-ac" <<'EOF'
#!/usr/bin/env bash
while IFS= read -r n; do [[ -n "$n" ]] && printf '"%s","4242","Console","1","1 K"\n' "$n"; done < "$AC_STATE"
EOF
    cat > "$stub_bin/taskkill-ac" <<'EOF'
#!/usr/bin/env bash
image="${*: -1}"
echo "$*" >> "$AC_STATE.log"
[[ "$image" == "${AC_STUCK:-}" ]] && exit 1
grep -vixF -- "$image" "$AC_STATE" > "$AC_STATE.new" || true
mv "$AC_STATE.new" "$AC_STATE"
EOF
    # explorer.exe starts the image a target names; powershell.exe knows Code.exe by path (gone after
    # the upgrade, so its shortcut is used) and hides Spotify's path, as for an elevated app.
    cat > "$stub_bin/explorer-ac" <<'EOF'
#!/usr/bin/env bash
echo "open $*" >> "$AC_STATE.log"
[[ -n "${AC_NO_START:-}" ]] && exit 1
case "$1" in *Code*) echo Code.exe ;; *Spotify*) echo Spotify.exe ;; esac >> "$AC_STATE"
exit 1
EOF
    cat > "$stub_bin/powershell.exe" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    *"Get-Process -Name 'Code'"*) printf 'C:\\Apps\\Code.exe\r\n' ;;
    *WScript.Shell*"'Code.exe'"*) [[ "$*" == *"'C:\\Apps\\Code.exe'"* ]] && printf 'C:\\Menu\\Code.lnk\r\n' ;;
    *WScript.Shell*"'Spotify.exe'"*) printf 'C:\\Menu\\Spotify.lnk\r\n' ;;
esac
exit 0
EOF
    chmod +x "$stub_bin/tasklist-ac" "$stub_bin/taskkill-ac" "$stub_bin/explorer-ac" "$stub_bin/powershell.exe"
    ac_table="Name               Id                         Version Available Source
-------------------------------------------------------------------------
Visual Studio Code Microsoft.VisualStudioCode 1.0     1.1       winget
Spotify Music      Spotify.Spotify            1.0     1.1       winget
Windows Terminal   Microsoft.WindowsTerminal  1.0     1.1       winget
Just               Casey.Just                 1.0     1.1       winget
4 upgrades available."
    run_ac() {
        printf 'Code.exe\nSpotify.exe\nWindowsTerminal.exe\n' > "$ac_state"; rm -rf "$ac_state.log" "$tmp_home/ac-state"
        printf '%s\n' "$1" | env -u TERM_PROGRAM HOME="$tmp_home" XDG_STATE_HOME="$tmp_home/ac-state" PATH="$stub_bin:$PATH" WINGET_BIN="$stub_bin/winget.exe" \
            GSUDO_BIN="$stub_bin/gsudo.exe" USER_APPLICATIONS_DIR="$tmp_home/no-apps" AC_STATE="$ac_state" QUIT_WAIT_SECONDS=1 \
            TASKLIST_BIN="$stub_bin/tasklist-ac" TASKKILL_BIN="$stub_bin/taskkill-ac" EXPLORER_BIN="$stub_bin/explorer-ac" WINGET_PREVIEW="$ac_table" RIGZ_APPS_AUTOCLOSE=1 "${@:2}" \
            script -qec "bash '$HOOK' update apps" /dev/null 2>&1 | tr -d '\r' || true
    }
    ac_out="$(run_ac y env GSUDO_REFUSES=Casey.Just WINGET_RETRY_OK=Casey.Just)"
    ac_all="$(cat "$ac_state.log" 2>/dev/null || true)"
    ac_log="$(grep '^/IM' <<<"$ac_all" || true)"
    ac_no="$(run_ac n env)"
    ac_no_log="$(cat "$ac_state.log" 2>/dev/null || true)"
    ac_stuck="$(run_ac y env AC_STUCK=Spotify.exe)"
    ac_keep="$(run_ac y env RIGZ_APPS_REOPEN=0)"
    ac_keep_log="$(cat "$ac_state.log" 2>/dev/null || true)"
    ac_dead="$(run_ac y env AC_NO_START=1)"
    rm -f "$stub_bin/powershell.exe"
    # 15h. The closed apps are reopened after the upgrade; RIGZ_APPS_REOPEN=0 leaves them closed.
    if [[ "$ac_all" == *'open C:\Menu\Code.lnk'* && "$ac_all" == *'open C:\Menu\Spotify.lnk'* \
        && "$ac_out" == *"Successfully installed"*"Reopened spotify"*"Reopened vscode"*"hooks: 1 ran"* \
        && "$ac_out" != *"could not reopen"* && "$ac_stuck" != *"Reopened spotify"* && "$ac_stuck" == *"Reopened vscode"* \
        && "$ac_keep_log" != *open* && "$ac_keep" == *"closed for the upgrade: spotify, vscode"* \
        && "$ac_dead" == *"could not reopen vscode after the upgrade"* ]]; then
        ok "15h. the update hook with RIGZ_APPS_AUTOCLOSE=1 reopens what it closed, not with RIGZ_APPS_REOPEN=0, and an app that stays closed is reported"
    else
        bad "15h. RIGZ_APPS_AUTOCLOSE=1 reopen" "$ac_all / $ac_out / stuck: $ac_stuck / keep: $ac_keep_log $ac_keep / dead: $ac_dead"
    fi
    if [[ "$ac_log" == $'/IM Code.exe\n/IM Spotify.exe' || "$ac_log" == $'/IM Spotify.exe\n/IM Code.exe' ]] \
        && [[ "$(grep -c 'gsudo ran:' <<<"$ac_out")" -eq 1 \
        && "$ac_out" == *"@('Microsoft.VisualStudioCode','Spotify.Spotify','Casey.Just')"* \
        && "$ac_out" == *"this shell may run inside it: windows-terminal"* \
        && "$ac_out" == *"Retrying Casey.Just without elevation"* && "$ac_out" == *"hooks: 1 ran, 0 failed"* && "$ac_out" != *"step(s) failed"* \
        && -z "$ac_no_log" && "$ac_no" == *"Skipping Windows host updates"* \
        && "$ac_stuck" == *"Could not close spotify"* && "$ac_stuck" == *"@('Microsoft.VisualStudioCode','Casey.Just')"* ]]; then
        ok "15g. the update hook with RIGZ_APPS_AUTOCLOSE=1 closes running apps after the prompt, upgrades all IDs with one elevation, and spares the terminal"
    else
        bad "15g. RIGZ_APPS_AUTOCLOSE=1" "$ac_log / $ac_out / no: $ac_no_log $ac_no / stuck: $ac_stuck"
    fi
    # 15d. winget exits 0 when installers fail: the summary reads each package's result, retries a
    #      user-scope package without elevation, and names a package winget never tried.
    printf '#!/usr/bin/env bash\nexit 0\n' > "$stub_bin/tasklist.exe"
    wg_table="Name          Id                      Version Available Source
-----------------------------------------------------------------------
Google Chrome Google.Chrome.EXE       1.0     2.0       winget
1Password CLI AgileBits.1Password.CLI 2.42.0  2.44.0    winget
Spotify       Spotify.Spotify         1.3.8   1.3.14    winget
Edge          Microsoft.Edge          159.1   159.2     winget
Pinned App    Pinned.App              1.0     2.0       winget
Other App     Other.App               1.0     2.0       winget
6 upgrades available."
    wg_run="(1/3) Found Google Chrome (EXE) [Google.Chrome.EXE] Version 2.0
This application is licensed to you by its owner.
Successfully installed
(2/3) Found 1Password CLI [AgileBits.1Password.CLI] Version 2.44.0
Successfully extracted archive
The requested operation is not permitted from an administrator context on packages installed within the user scope.
(3/3) Found Spotify [Spotify.Spotify] Version 1.3.14
Starting package install...
Installer failed with exit code: 23
1 package(s) have upgrades blocked because newer versions use a different install technology than the current installation."
    wg_state="$tmp_home/wg-state"
    rm -rf "$wg_state"
    wg_out="$(run_tty_update env XDG_STATE_HOME="$wg_state" TASKLIST_BIN="$stub_bin/tasklist.exe" WINGET_PREVIEW="$wg_table" \
        GSUDO_OUTPUT="$wg_run" WINGET_RETRY_OK=AgileBits.1Password.CLI WINGET_PINS="Pinned.App 1.0 Pinning")"
    # 15f. The next run upgrades the remembered package without elevation, before the elevated upgrade.
    wg_out2="$(run_tty_update env XDG_STATE_HOME="$wg_state" TASKLIST_BIN="$stub_bin/tasklist.exe" WINGET_PREVIEW="$wg_table" \
        GSUDO_OUTPUT="$wg_run" WINGET_RETRY_OK=AgileBits.1Password.CLI)"
    rm -f "$stub_bin/gsudo.exe" "$stub_bin/tasklist.exe"
    if [[ "$(cat "$wg_state/rigz/winget-unelevated.txt" 2>/dev/null)" == "AgileBits.1Password.CLI" \
        && "$wg_out2" == *"Upgrading AgileBits.1Password.CLI without elevation"*"Elevating with gsudo.exe"* ]]; then
        ok "15f. the update hook of apps remembers a package that upgraded only without elevation, and upgrades it that way first next time"
    else
        bad "15f. remembered unelevated winget package" "$(cat "$wg_state/rigz/winget-unelevated.txt" 2>/dev/null) / $wg_out2"
    fi
    if [[ "$wg_out" == *"Retrying AgileBits.1Password.CLI without elevation"* \
        && "$wg_out" == *"Retrying Spotify.Spotify without elevation"* \
        && "$wg_out" == *"Microsoft.Edge updates itself"* && "$wg_out" != *"try Microsoft.Edge"* \
        && "$wg_out" == *"winget: Pinned.App is pinned"* \
        && "$wg_out" == *"winget did not try Other.App: its newer version probably uses a different install technology"* \
        && "$wg_out" == *"winget args: upgrade --exact --id AgileBits.1Password.CLI --silent"* \
        && "$wg_out" == *"Google.Chrome.EXE        1.0 -> 2.0"* \
        && "$wg_out" == *"AgileBits.1Password.CLI  2.42.0 -> 2.44.0"* \
        && "$wg_out" == *"  - failed: winget Spotify.Spotify: Installer failed with exit code: 23 (re-run: rigz update apps)"* \
        && "$wg_out" != *"winget upgrade (re-run"* \
        && "$wg_out" == *"failed: 1 step(s) failed (fix: rigz update apps)"* \
        && "$wg_out" != *"licensed to you by its owner"* \
        && "$(grep -c 'Google Chrome Google.Chrome.EXE' <<<"$wg_out")" -eq 1 ]]; then
        ok "15d. the update hook of apps reads each winget package's result, retries user-scope packages unelevated, hides winget boilerplate, and summarizes"
    else
        bad "15d. winget results in update summary" "$wg_out"
    fi
    if [[ "$tty_out" == *"Left out while running: vscode (Code.exe). Close them, then run: rigz update apps"* \
        && "$tty_out" == *"@('Spotify.Spotify')"*"& '$stub_bin/winget.exe' upgrade --exact --id \$id --silent"* \
        && "$tty_out" != *"upgrade --all"* && "$tty_out" != *"'Microsoft.VisualStudioCode'"* \
        && "$notty_out" == *"Left out while running: vscode (Code.exe)"* \
        && "$notty_out" == *"winget args: upgrade --exact --id Spotify.Spotify --silent"* && "$notty_out" != *"upgrade --all"* \
        && "$flat_out" == *"The upgrade list could not be read"* && "$flat_out" == *"winget args: upgrade --all"* ]]; then
        ok "15c. the update hook of apps leaves running apps out of the winget upgrade (terminal or not) and upgrades the rest by ID"
    else
        bad "15c. running apps in update" "$tty_out / $notty_out / $flat_out"
    fi
    if [[ "$deny_out" == *'reported "Access is denied." but exited 0'* && "$deny_out" == *"winget upgrade failed"* \
        && "$allow_out" == *"gsudo ran: $stub_bin/winget.exe upgrade --all --silent"* && "$allow_out" != *"winget upgrade failed"* ]]; then
        ok "15b. the update hook of apps, in a terminal, elevates winget via gsudo.exe and fails on \"Access is denied.\" with exit 0"
    else
        bad "15b. gsudo denial detection" "$deny_out / $allow_out"
    fi
fi
# 15i. An in-place edit during a run does not break it: the brew stub inserts lines at the top of
# the hook, which is the file that bash reads during the run.
edit_root="$tmp_home/edit-root"
mkdir -p "$edit_root/modules"
cp -R "$ROOT/modules/apps" "$edit_root/modules/"
cp -R "$ROOT/lib" "$edit_root/"
cp "$stub_bin/brew" "$tmp_home/brew.orig"
cat > "$stub_bin/brew" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == update ]]; then
    body="$(cat "$EDIT_TARGET")"
    { printf '#!/usr/bin/env bash\n'; printf ') broken line %s\n' {1..400}; printf '%s\n' "$body"; } > "$EDIT_TARGET"
fi
exit 0
EOF
edit_rc=0
edit_out="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" RIGZ_ROOT="$edit_root" EDIT_TARGET="$edit_root/modules/apps/hooks/update.sh" WINGET_BIN="$stub_bin/winget.exe" \
    USER_APPLICATIONS_DIR="$tmp_home/no-apps" bash "$HOOK" update apps 2>&1 </dev/null)" || edit_rc=$?
mv "$tmp_home/brew.orig" "$stub_bin/brew"
if [[ "$edit_rc" -eq 0 && "$edit_out" == *"hooks: 1 ran, 0 failed"* && "$edit_out" != *"syntax error"* ]] \
    && grep -q '^) broken line 400$' "$edit_root/modules/apps/hooks/update.sh"; then
    ok "15i. an edit of the update hook during a run does not break the run"
else
    bad "15i. the update hook edited during a run" "rc=$edit_rc $edit_out"
fi
update_brew="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" WINGET_BIN="$stub_bin/winget.exe" USER_APPLICATIONS_DIR="$tmp_home/no-apps" bash "$HOOK" update apps 2>&1 || true)"
rm -f "$tmp_home/sudo.log"
update_apt="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" SUDO_LOG="$tmp_home/sudo.log" bash "$HOOK" update tool-wsl 2>&1 || true)"
apt_calls="$(cat "$tmp_home/sudo.log" 2>/dev/null)"
update_omz="$(HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 bash "$HOOK" update tool-omz 2>&1)"
# 15e. Without cached sudo credentials, apt is skipped and the result is needs-person, never a prompt.
apt_rc=0
update_apt_nopw="$(HOME="$tmp_home" PATH="$stub_bin:$PATH" SUDO_NEEDS_PASSWORD=1 bash "$HOOK" update tool-wsl 2>&1 </dev/null)" || apt_rc=$?
if [[ "$apt_rc" -eq 1 && "$update_apt_nopw" == *"needs-person: 1 step(s) wait for a person"* \
    && "$update_apt_nopw" == *"  - skipped: apt: sudo needs a password and nobody typed it (run in a terminal: rigz update tool-wsl)"* \
    && "$update_apt_nopw" != *"apt-get update"* ]]; then
    ok "15e. the update hook of tool-wsl skips apt when sudo needs a password, and the result is needs-person"
else
    bad "15e. the update hook of tool-wsl, sudo skip" "rc=$apt_rc $update_apt_nopw"
fi
rm -f "$stub_bin/winget.exe" "$stub_bin/brew" "$stub_bin/sudo" "$stub_bin/apt-get"
if [[ "$update_brew" == *"winget args: upgrade --all --silent --disable-interactivity --accept-source-agreements --accept-package-agreements"* && "$apt_calls" == *"sudo args: -n -- apt-get update -q"* && "$apt_calls" == *"sudo args: -n -- env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y -q"* && "$update_apt" != *"Unpacking"* && "$update_apt" == *"apt/curl                 8.1 -> 8.2"* && "$update_apt" == *"apt/libperl5.40          5.40.6 -> 5.40.7"* && "$update_apt" == *"apt kept back: libgbm1 mesa-vulkan-drivers"* && "$update_apt" == *"apt/oldpkg               1.0 removed"* && "$update_omz" == *"Updating Oh My Zsh, Powerlevel10k, and custom plugins"* && "$update_omz" == *"ok: Oh My Zsh, the prompt and the plugins are up to date"* ]]; then
    ok "15. the update hooks: apps upgrades winget apps, tool-wsl upgrades apt packages as root through rigz, tool-omz updates Oh My Zsh"
else
    bad "15. the update hooks of apps, tool-wsl and tool-omz failed" "$update_brew / $update_apt / $update_omz"
fi

# 16. Verify doctor.sh selective flags (-s, -f) and deprecation of pj, s-gemini, sbx-gemini shims
mkdir -p "$tmp_home/.local/bin"
# doctor checks gik -C -j: a stub reports one installed client and no missing tool,
# or the JSON in GIK_STUB_JSON.
cat > "$tmp_home/.local/bin/gik" <<'GIKSTUB'
#!/bin/sh
if [ -n "$GIK_STUB_JSON" ]; then printf '%s\n' "$GIK_STUB_JSON"; exit 0; fi
printf '%s\n' '{"clients":[{"name":"lazygit","installed":true,"default":true}],"tools":[{"name":"git","installed":true}]}'
GIKSTUB
chmod +x "$tmp_home/.local/bin/gik"
touch "$tmp_home/.local/bin/s-gemini" "$tmp_home/.local/bin/sbx-gemini"
doc_warn="$(HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$tmp_home/.local/bin:$stub_bin:$CLEAN_PATH" bash "$HOOK" check "${SHELL_MODULES[@]}" 2>&1 || true)"
doc_out="$(HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$tmp_home/.local/bin:$stub_bin:$CLEAN_PATH" bash -c 'h="$0"; bash "$h" setup; bash "$h" check "$@"' "$HOOK" "${SHELL_MODULES[@]}" 2>&1 || true)"
if [[ "$doc_warn" == *"s-gemini"* && "$doc_warn" == *"DEPRECATED"* ]] \
    && [[ "$doc_out" == *"hooks: 6 ran, 0 failed"* && "$(grep -c 'rigz shell init' "$tmp_home/.zshrc")" == 1 && "$(sed -n 3p "$tmp_home/.local/bin/s-claude")" == 'exec rigz ai claude -r -s seatbelt "$@"' && ! -e "$tmp_home/.local/bin/pj" && ! -e "$tmp_home/.local/bin/s-gemini" && ! -e "$tmp_home/.local/bin/sbx-gemini" ]]; then
    ok "16. the check hooks of the shell modules pass after setup, which writes the shims and the startup block of rigz, and removes deprecated pj/s-gemini shims"
else
    bad "16. the check hooks after setup, or the removal of retired shims, failed" "$doc_out"
fi

# 16b. Doctor names each fault of the shell integration, and -f repairs what rigz owns: a file of
# the user under a shim name, a shim that rigz wrote with old content, a changed startup block, a
# shell file that rigz left out, and rigz missing from PATH.
doc_env16=(HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$tmp_home/.local/bin:$stub_bin:$CLEAN_PATH")
printf '#!/bin/sh\necho mine\n' > "$tmp_home/.local/bin/s-codex"; chmod +x "$tmp_home/.local/bin/s-codex"
printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz ai agy "$@"\n' > "$tmp_home/.local/bin/s-agy"; chmod +x "$tmp_home/.local/bin/s-agy"
sed -i.bak 's/rigz shell init zsh/rigz shell init zsh --changed/' "$tmp_home/.zshrc"; rm -f "$tmp_home/.zshrc.bak"
doc_faults="$(env "${doc_env16[@]}" RIGZ_STUB_LEFT_OUT=1 bash "$HOOK" check "${SHELL_MODULES[@]}" 2>&1 || true)"
# PATH without rigz: without the stand-in, and without a rigz of the machine. Homebrew puts rigz
# into a folder that also holds the tools the check needs, so such a folder is not dropped: a
# folder of links to everything in it but rigz takes its place.
doc_norigz_path=""
while IFS= read -r path_dir; do
    [[ -n "$path_dir" && "$path_dir" != "$rigz_stub_dir" ]] || continue
    if [[ -x "$path_dir/rigz" ]]; then
        mirror="$(mktemp -d "$tmp_home/no-rigz.XXXXXX")"
        for tool in "$path_dir"/*; do
            [[ "${tool##*/}" == rigz ]] || ln -s "$tool" "$mirror/${tool##*/}"
        done
        path_dir="$mirror"
    fi
    doc_norigz_path+="${doc_norigz_path:+:}$path_dir"
done < <(tr ':' '\n' <<<"$tmp_home/.local/bin:$stub_bin:$CLEAN_PATH")
doc_norigz="$(env "${doc_env16[@]}" PATH="$doc_norigz_path" bash "$HOOK" check "${SHELL_MODULES[@]}" 2>&1 || true)"
doc_fix_rc=0; doc_fix="$(env "${doc_env16[@]}" bash -c 'h="$0"; bash "$h" setup; bash "$h" check "$@"' "$HOOK" "${SHELL_MODULES[@]}" 2>&1)" || doc_fix_rc=$?
foreign_kept="$(cat "$tmp_home/.local/bin/s-codex")"
rm -f "$tmp_home/.local/bin/s-codex"
doc_clean="$(env "${doc_env16[@]}" bash -c 'h="$0"; bash "$h" setup; bash "$h" check "$@"' "$HOOK" "${SHELL_MODULES[@]}" 2>&1 || true)"
if [[ "$doc_faults" == *"s-codex"*"not written by rigz"* && "$doc_faults" == *"s-agy"*"out of date"* && "$doc_faults" == *"the managed block in ~/.zshrc was changed"* \
    && "$doc_faults" == *"rigz shell files"*"core left out"* && "$doc_norigz" == *"rigz"*"not on PATH"* ]] \
    && [[ "$doc_fix_rc" -ne 0 && "$doc_fix" == *"s-codex was not written by rigz, so it is kept"* && "$foreign_kept" == $'#!/bin/sh\necho mine' ]] \
    && [[ "$(sed -n 3p "$tmp_home/.local/bin/s-agy")" == 'exec rigz ai agy -r -s seatbelt "$@"' && "$(grep -cF 'eval "$(rigz shell init zsh)"' "$tmp_home/.zshrc")" == 1 ]] \
    && [[ "$doc_clean" == *"hooks: 6 ran, 0 failed"* ]]; then
    ok "16b. the check hooks name a foreign shim, a stale shim, a changed block, a shell file left out and a missing rigz; setup repairs what rigz owns and keeps the file of the user"
else
    bad "16b. doctor shell integration faults" "$doc_faults / $doc_norigz / rc=$doc_fix_rc $doc_fix / $doc_clean"
fi

# 16c. doctor -s checks gik: missing, and installed without a client or a helper tool.
doc_env=(HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$tmp_home/.local/bin:$CLEAN_PATH")
mv "$tmp_home/.local/bin/gik" "$tmp_home/gik.stub"
# A gik installed on the host (rigz setup puts one in the Homebrew bin) would still be found. Each PATH
# directory holding one is replaced by a mirror without it; the Homebrew bin keeps brew, so doctor
# does not put the real directory back.
nogik_path="$tmp_home/.local/bin"
IFS=: read -r -a clean_dirs <<<"$CLEAN_PATH"
for d in "${clean_dirs[@]}"; do
    if [[ -n "$d" && -x "$d/gik" ]]; then
        mirror="$tmp_home/nogik-path/${#nogik_path}"
        mkdir -p "$mirror"
        for f in "$d"/*; do
            [[ "$(basename "$f")" == gik ]] || ln -sf "$f" "$mirror/"
        done
        d="$mirror"
    fi
    nogik_path+=":$d"
done
doc_nogik="$(env "${doc_env[@]}" PATH="$nogik_path" bash "$HOOK" check "${SHELL_MODULES[@]}" 2>&1 || true)"
mv "$tmp_home/gik.stub" "$tmp_home/.local/bin/gik"
doc_noclient="$(env "${doc_env[@]}" GIK_STUB_JSON='{"clients":[{"name":"lazygit","installed":false,"default":false}],"tools":[{"name":"fzf","installed":false}]}' bash "$HOOK" check "${SHELL_MODULES[@]}" 2>&1 || true)"
doc_gik_ok="$(env "${doc_env[@]}" bash "$HOOK" check "${SHELL_MODULES[@]}" 2>&1 || true)"
if [[ "$doc_nogik" == *"gik"*"MISSING (run: brew trust --formula igorlino/tap/gik && brew install igorlino/tap/gik"* \
    && "$doc_noclient" == *"missing: a git client, fzf (run: gik -C)"* \
    && "$doc_gik_ok" == *"gik"*", client: lazygit)"* ]]; then
    ok "16c. the check hook of core reports gik with its default client, a missing gik, and a gik without a client"
else
    bad "16c. doctor gik checks" "$doc_nogik / $doc_noclient / $doc_gik_ok"
fi

# 16d. brew_trust_formula trusts only an owner/tap/name formula, skips a brew without trust,
#      brew_trust_cask trusts a cask with --cask, and the install hints name the trust step
#      (Homebrew 7 refuses untrusted taps)
trust_bin="$tmp_home/trustbin"; mkdir -p "$trust_bin"
cat > "$trust_bin/brew" <<'BREWSTUB'
#!/bin/sh
printf '%s\n' "$*" >> "$BREW_LOG"
if [ "$1" = trust ] && [ -n "$BREW_NO_TRUST" ]; then exit 1; fi
exit 0
BREWSTUB
chmod +x "$trust_bin/brew"
trust_log="$tmp_home/brew.log"
: > "$trust_log"
BREW_LOG="$trust_log" bash -c "source '$ROOT/lib/brew-trust.sh'; brew_trust_formula igorlino/tap/gik '$trust_bin/brew'; brew_trust_formula jq '$trust_bin/brew'"
trust_calls="$(cat "$trust_log")"
: > "$trust_log"
notrust_rc=0
BREW_LOG="$trust_log" BREW_NO_TRUST=1 bash -c "source '$ROOT/lib/brew-trust.sh'; brew_trust_formula igorlino/tap/gik '$trust_bin/brew'" || notrust_rc=$?
notrust_calls="$(cat "$trust_log")"
: > "$trust_log"
BREW_LOG="$trust_log" bash -c "source '$ROOT/lib/brew-trust.sh'; brew_trust_cask docker/tap/sbx '$trust_bin/brew'; brew_trust_cask docker '$trust_bin/brew'"
cask_calls="$(cat "$trust_log")"
trust_hint="$(bash -c "source '$ROOT/lib/brew-trust.sh'; brew_install_hint igorlino/tap/gik; echo; brew_install_hint jq")"
if [[ "$trust_calls" == $'trust --help\ntrust --formula igorlino/tap/gik' \
    && "$notrust_rc" -eq 0 && "$notrust_calls" == "trust --help" \
    && "$cask_calls" == $'trust --help\ntrust --cask docker/tap/sbx' \
    && "$trust_hint" == $'brew trust --formula igorlino/tap/gik && brew install igorlino/tap/gik\nbrew install jq' ]]; then
    ok "16d. brew_trust_formula and brew_trust_cask trust one tap formula or cask only, skip an old brew, and hints name the trust step"
else
    bad "16d. brew trust helper" "calls=[$trust_calls] notrust=[$notrust_rc $notrust_calls] cask=[$cask_calls] hint=[$trust_hint]"
fi

# 17. Verify ghostty.sh and vscode.sh (extensions, uncurated removal, and smart settings)
ghostty_cfg="$tmp_home/ghostty/config"
GHOSTTY_CONFIG_PATH="$ghostty_cfg" bash "$ROOT/modules/tool-ghostty/ghostty.sh" -f 28 >/dev/null
vscode_state="$tmp_home/vscode-installed.txt"
cat > "$vscode_state" <<'EOF'
anthropic.claude-code@2.1.309
openai.chatgpt@26.1007.21434
openai.codex-audio@26.1007.21434
orenmaoz.markco@0.1.15
EOF
mock_code="$tmp_home/mock-code"
cat > "$mock_code" <<EOF
#!/usr/bin/env bash
set -euo pipefail
STATE_FILE="$vscode_state"
case "\${1:-}" in
    --list-extensions)
        if [[ "\${2:-}" == "--show-versions" ]]; then cat "\$STATE_FILE"; else cut -d'@' -f1 "\$STATE_FILE"; fi ;;
    --install-extension)
        ext="\${2:-}"
        grep -qi "^\${ext}@" "\$STATE_FILE" || echo "\${ext}@1.0.0" >> "\$STATE_FILE" ;;
    --uninstall-extension)
        ext="\${2:-}"
        grep -vi "^\${ext}@" "\$STATE_FILE" > "\${STATE_FILE}.tmp" || true
        mv "\${STATE_FILE}.tmp" "\$STATE_FILE" ;;
    --update-extensions)
        echo "Updating extensions..." ;;
esac
EOF
chmod +x "$mock_code"
vscode_settings="$tmp_home/Code/User/settings.json"
mkdir -p "$(dirname "$vscode_settings")"
printf '{"security.workspace.trust.untrustedFiles":"open","custom.key":"keep"}\n' > "$vscode_settings"
vscode_host_ext="$tmp_home/win-vscode-exts"
mkdir -p "$vscode_host_ext/stale.corrupt-0.1.0"
cat > "$vscode_host_ext/extensions.json" <<'EOF'
[
  {"identifier":{"id":"ms-vscode-remote.remote-wsl"},"version":"1.104.7"},
  {"identifier":{"id":"ms-vscode-remote.remote-containers"},"version":"0.469.0"},
  {"identifier":{"id":"johnpapa.vscode-peacock"},"version":"4.5.1"}
]
EOF

VSCODE_BIN="$mock_code" VSCODE_HOST_EXT_DIR="$vscode_host_ext" VSCODE_SETTINGS_PATH="$vscode_settings" bash "$ROOT/modules/tool-vscode/vscode.sh" -x uncurated -e yaml -e pdf -e remote-wsl -s >/dev/null
if VSCODE_BIN="$mock_code" VSCODE_HOST_EXT_DIR="$vscode_host_ext" VSCODE_SETTINGS_PATH="$vscode_settings" bash "$ROOT/modules/tool-vscode/vscode.sh" -c >/dev/null 2>&1 \
    && grep -q 'redhat.vscode-yaml' "$vscode_state" \
    && grep -q 'mathematic.vscode-pdf' "$vscode_state" \
    && grep -q 'ms-vscode-remote.remote-wsl' "$vscode_state" \
    && ! grep -q 'orenmaoz.markco' "$vscode_state" \
    && [[ ! -d "$vscode_host_ext/stale.corrupt-0.1.0" ]] \
    && [[ "$(jq -r '.["custom.key"]' "$vscode_settings")" == "keep" ]] \
    && [[ "$(jq -r '.["extensions.allowed"]["mathematic.vscode-pdf"]' "$vscode_settings")" == "true" ]] \
    && [[ "$(jq -r '.["extensions.allowed"]["microsoft"]' "$vscode_settings")" == "true" ]] \
    && [[ "$(jq -r '.["security.workspace.trust.untrustedFiles"]' "$vscode_settings")" == "prompt" ]]; then
    ok "17. modules/tool-ghostty/ghostty.sh and modules/tool-vscode/vscode.sh configure settings, install curated extensions, and prune uncurated ones"
else
    bad "17. ghostty.sh / vscode.sh failed" "$(cat "$vscode_state")"
fi

# 17b. -e all installs host-scoped extensions (remote-wsl) before WSL-scoped ones, so the VS Code
# Server exists before WSL extensions install (otherwise they land on the Windows host)
order_state="$tmp_home/vscode-order-state.txt"
: > "$order_state"
order_log="$tmp_home/vscode-order.log"
order_code="$tmp_home/order-code"
cat > "$order_code" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
    --list-extensions) cat "$order_state" ;;
    --install-extension) echo "\${2:-}" >> "$order_log"; echo "\${2:-}" >> "$order_state" ;;
esac
EOF
chmod +x "$order_code"
VSCODE_BIN="$order_code" VSCODE_SETTINGS_PATH="$tmp_home/order-settings.json" bash "$ROOT/modules/tool-vscode/vscode.sh" -e all >/dev/null 2>&1 || true
host_ids="$(jq -r '[.[] | select(.scope == "host") | .id] | length' "$ROOT/modules/tool-vscode/data/vscode-extensions.linux.json")"
first_ids="$(head -n "$host_ids" "$order_log" 2>/dev/null | sort | tr '\n' ' ')"
want_ids="$(jq -r '.[] | select(.scope == "host") | .id' "$ROOT/modules/tool-vscode/data/vscode-extensions.linux.json" | sort | tr '\n' ' ')"
if [[ "$host_ids" -gt 0 && -n "$want_ids" && "$first_ids" == "$want_ids" ]]; then
    ok "17b. vscode.sh -e all installs host-scoped extensions (remote-wsl) before WSL-scoped ones"
else
    bad "17b. vscode.sh -e all install order" "first: $first_ids | want: $want_ids | $(tr '\n' ' ' < "$order_log" 2>/dev/null)"
fi

# 17c. An install the code CLI accepts without installing is a failure, and a catalog entry's
# skip_platforms is skipped (and listed as such) on a matching platform
sp_dir="$(mktemp -d)"
sp_state="$sp_dir/state.txt"
: > "$sp_state"
sp_code="$sp_dir/code"
cat > "$sp_code" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
    --list-extensions) cat "$sp_state" ;;
    --install-extension) [[ "\${2:-}" == "kit.refused" ]] || echo "\${2:-}" >> "$sp_state" ;;
esac
EOF
chmod +x "$sp_code"
sp_catalog="$sp_dir/catalog.json"
cat > "$sp_catalog" <<'EOF'
[
  {"key": "fine", "id": "kit.fine", "category": "dx", "description": "Installs fine"},
  {"key": "refused", "id": "kit.refused", "category": "dx", "description": "The CLI exits 0 but does not install it"},
  {"key": "arm-only", "id": "kit.arm-only", "category": "dx", "description": "Unavailable on linux-arm64", "skip_platforms": ["linux-arm64"]}
]
EOF
sp_env=(VSCODE_BIN="$sp_code" VSCODE_EXT_JSON_PATH="$sp_catalog" VSCODE_SETTINGS_PATH="$sp_dir/settings.json" VSCODE_PLATFORM=linux-arm64)
sp_rc=0
sp_out="$(env "${sp_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -e all 2>&1)" || sp_rc=$?
sp_list="$(env "${sp_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -l 2>&1)"
sp_check="$(env "${sp_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -c 2>&1 || true)"
printf '[{"key":"x","id":"kit.x","category":"dx","description":"d","skip_platforms":["beos-x64"]}]\n' > "$sp_dir/bad.json"
sp_bad_rc=0
env "${sp_env[@]}" VSCODE_EXT_JSON_PATH="$sp_dir/bad.json" bash "$ROOT/modules/tool-vscode/vscode.sh" -V >/dev/null 2>&1 || sp_bad_rc=$?
if [[ "$sp_rc" -ne 0 ]] \
    && [[ "$sp_out" == *"Failed to install kit.refused"* ]] \
    && [[ "$sp_out" == *"Skipping kit.arm-only"* ]] \
    && grep -qx 'kit.fine' "$sp_state" && ! grep -q 'arm-only' "$sp_state" \
    && [[ "$sp_list" == *"n/a here"* ]] \
    && [[ "$sp_check" == *"Skipped on linux-arm64"* ]] \
    && [[ "$sp_bad_rc" -ne 0 ]]; then
    ok "17c. vscode.sh verifies installs by listing extensions again and honours skip_platforms in -e, -l, -c, and -V"
else
    bad "17c. vscode.sh install verification / skip_platforms" "rc=$sp_rc bad_rc=$sp_bad_rc | $sp_out | $sp_list | $sp_check"
fi
rm -rf "$sp_dir"

# 18. Verify ghostty.sh -s alias and config.ghostty discovery, plus invalid size rejection
gh_home="$(mktemp -d)"
gh_cfg="$gh_home/Library/Application Support/com.mitchellh.ghostty/config.ghostty"
mkdir -p "$(dirname "$gh_cfg")"
printf 'theme = dark\nfont-size = 12' > "$gh_cfg"
mock_ghostty_dir="$gh_home/bin"
mkdir -p "$mock_ghostty_dir"
printf '#!/usr/bin/env bash\nexit 0\n' > "$mock_ghostty_dir/ghostty"
chmod +x "$mock_ghostty_dir/ghostty"
gh_out="$(HOME="$gh_home" XDG_CONFIG_HOME="$gh_home/.config" PATH="$mock_ghostty_dir:$PATH" bash "$ROOT/modules/tool-ghostty/ghostty.sh" -s 18 && HOME="$gh_home" XDG_CONFIG_HOME="$gh_home/.config" PATH="$mock_ghostty_dir:$PATH" bash "$ROOT/modules/tool-ghostty/ghostty.sh" -s 18 && HOME="$gh_home" XDG_CONFIG_HOME="$gh_home/.config" PATH="$mock_ghostty_dir:$PATH" bash "$ROOT/modules/tool-ghostty/ghostty.sh" -c 2>&1)"
gh_bad_rc=0
HOME="$gh_home" XDG_CONFIG_HOME="$gh_home/.config" bash "$ROOT/modules/tool-ghostty/ghostty.sh" -s big >/dev/null 2>&1 || gh_bad_rc=$?
if [[ "$gh_out" == *"font-size = 18"* && "$(grep -c '^font-size' "$gh_cfg")" -eq 1 ]] && grep -q '^theme = dark$' "$gh_cfg" && [[ "$gh_bad_rc" -ne 0 ]]; then
    ok "18. modules/tool-ghostty/ghostty.sh -s alias sets font-size idempotently in config.ghostty, preserves other settings, and rejects invalid sizes"
else
    bad "18. modules/tool-ghostty/ghostty.sh -s / config.ghostty failed" "$gh_out / $(cat "$gh_cfg")"
fi
rm -rf "$gh_home"

# 19. A second and a third setup keep one startup block with one line of code, and fifteen shims.
for _ in 1 2; do
    HOME="$tmp_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$tmp_home/.local/bin:$CLEAN_PATH" bash "$HOOK" setup >/dev/null 2>&1
done
block_lines="$(sed -n '/^# >>> rigz /,/^# <<< rigz <<<$/p' "$tmp_home/.zshrc")"
shim_count="$(grep -lx '# managed by rigz' "$tmp_home/.local/bin"/s-* "$tmp_home/.local/bin"/sbx-* 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$(wc -l <<<"$block_lines" | tr -d ' ')" == 3 && "$(sed -n 2p <<<"$block_lines")" == 'command -v rigz >/dev/null 2>&1 && eval "$(rigz shell init zsh)"' && "$shim_count" == 10 ]] \
    && ! grep -q "$ROOT" "$tmp_home/.zshrc" "$tmp_home/.local/bin"/s-* "$tmp_home/.local/bin"/sbx-*; then
    ok "19. setup reruns keep one startup block and fifteen shims, and none holds a path into the repository"
else
    bad "19. a rerun of setup changed the block or the shims" "$block_lines / shims=$shim_count"
fi

# 19b. A file of the user's own under a shim name. Setup must keep it, name it, write the other
# shims and the block, and exit non-zero.
sf_home="$(mktemp -d)"
mkdir -p "$sf_home/.local/bin"
printf '#!/bin/sh\necho my own launcher\n' > "$sf_home/.local/bin/s-claude"
chmod +x "$sf_home/.local/bin/s-claude"
sf_rc=0
sf_out="$(HOME="$sf_home" ZSH="$tmp_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$sf_home/.local/bin:$CLEAN_PATH" bash "$HOOK" setup 2>&1)" || sf_rc=$?
if [[ "$sf_rc" -ne 0 && "$sf_out" == *"$sf_home/.local/bin/s-claude was not written by rigz, so it is kept"* && "$sf_out" == *"a shim was not written"* ]] \
    && [[ "$sf_out" != *"Installed the sandboxed agent shims"* ]] \
    && grep -q 'my own launcher' "$sf_home/.local/bin/s-claude" && grep -qx '# managed by rigz' "$sf_home/.local/bin/sbx-claude" && grep -q 'rigz shell init' "$sf_home/.zshrc"; then
    ok "19b. setup keeps a user's own file under a shim name, names it, writes the rest, and exits non-zero"
else
    bad "19b. setup mishandled a user's own file under a shim name" "rc=$sf_rc $sf_out"
fi
rm -rf "$sf_home"

# 20. Verify rigz ai {agy,claude,codex} sandboxing and multi-repo mounts
extra_repo="$tmp_home/sibling-repo"
mkdir -p "$extra_repo"
agy_cfg_out="$(HOME="$tmp_home" bash "$ROOT/modules/ai-launchers/agy.sh" -S seatbelt -c 2>&1)"
agy_dry="$(HOME="$tmp_home" bash "$ROOT/modules/ai-launchers/agy.sh" -s seatbelt -d "$extra_repo" -n -- -p "hello" 2>&1)"
claude_dry="$(HOME="$tmp_home" bash "$ROOT/modules/ai-launchers/claude.sh" -s seatbelt -d "$extra_repo:ro" -n 2>&1)"
codex_dry="$(HOME="$tmp_home" bash "$ROOT/modules/ai-launchers/codex.sh" -s seatbelt -P workspace-write -d "$extra_repo:ro" -n 2>&1)"

if [[ "$(jq -r '.enableTerminalSandbox' "$tmp_home/.gemini/antigravity-cli/settings.json")" == "true" ]] \
    && [[ "$agy_cfg_out" == *"enableTerminalSandbox=true"* ]] \
    && [[ "$agy_dry" == *"agy --sandbox --add-dir"*"-p hello"* ]] \
    && [[ "$claude_dry" == *"--settings"* && "$claude_dry" == *"--add-dir"* ]] \
    && [[ "$codex_dry" == "codex -s workspace-write" ]]; then
    ok "20. the agy, claude and codex launchers support sandboxing (-s/-S, -P for codex) and multi-repo mounts (-d; codex keeps :ro out of --add-dir)"
else
    bad "20. the agy, claude and codex launchers sandboxing/multi-repo test failed" "$agy_dry / $claude_dry / $codex_dry"
fi

# 21. Verify rigz sbx (run.sh two-layer multi-repo mount bridging, setup.sh credential bindings, and v3 kit files)
sbx_dry="$(HOME="$tmp_home" bash "$ROOT/modules/sbx/run.sh" -a agy -d "$extra_repo:ro" -n -- -p "audit" 2>&1)"
sbx_cred_file="$tmp_home/.config/sbx/credentials.yaml"
mock_sbx_dir="$tmp_home/mock-sbx-bin"
mkdir -p "$mock_sbx_dir"
printf '#!/usr/bin/env bash\nexit 0\n' > "$mock_sbx_dir/sbx"
chmod +x "$mock_sbx_dir/sbx"
PATH="$mock_sbx_dir:$PATH" OP_ACCOUNT=test SBX_CREDENTIALS_FILE="$sbx_cred_file" bash "$ROOT/modules/sbx/setup.sh" -a agy -r 'op://Private/Google AI Studio/credential' >/dev/null 2>&1
if [[ "$sbx_dry" == *" $ROOT/modules/sbx/assets/ai-sandbox --kit-arg agent=agy"* ]] \
    && [[ "$sbx_dry" == *"RTK_TELEMETRY_DISABLED=1"* && "$sbx_dry" != *"AGY_SANDBOX"* ]] \
    && [[ "$sbx_dry" == *"$extra_repo:ro -- --add-dir"* ]] \
    && [[ -f "$sbx_cred_file" ]] && grep -q 'generativelanguage.googleapis.com' "$sbx_cred_file" \
    && [[ -f "$ROOT/modules/sbx/assets/ai-sandbox/ai-sandbox.yaml" && -f "$ROOT/modules/sbx/assets/ai-sandbox/ai-sandbox.dockerfile" ]]; then
    ok "21. modules/sbx/{run,setup}.sh bridge multi-repo mounts to both VM and inner CLI and pre-approve v3 kit credential bindings"
else
    bad "21. modules/sbx/{run,setup}.sh failed" "$sbx_dry"
fi

# 22. Verify setup.sh -u removes the shims, the managed ~/.zshrc block, and bundled skills, keeping user lines
uninstall_home="$(mktemp -d)"
mkdir -p "$uninstall_home/.local/bin"
printf 'export KEEP_ME=1\n' > "$uninstall_home/.zshrc"
HOME="$uninstall_home" ZSH="$uninstall_home/.oh-my-zsh" OMZ_SKIP_FONT=1 RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$uninstall_home/.local/bin:$CLEAN_PATH" bash "$HOOK" setup >/dev/null 2>&1
setup_wired_lz_zo=0
if grep -qF "alias lg='lazygit'" "$uninstall_home/.zshrc" && grep -qF 'zoxide init zsh' "$uninstall_home/.zshrc"; then setup_wired_lz_zo=1; fi
setup_shims=0
if [[ "$(grep -lx '# managed by rigz' "$uninstall_home/.local/bin"/s-* "$uninstall_home/.local/bin"/sbx-* 2>/dev/null | wc -l | tr -d ' ')" == 10 ]] \
    && grep -q 'rigz shell init' "$uninstall_home/.zshrc"; then setup_shims=1; fi
HOME="$uninstall_home" RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$CLEAN_PATH" bash "$HOOK" uninstall >/dev/null 2>&1
if [[ -z "$(ls -A "$uninstall_home/.local/bin")" ]] && [[ "$setup_wired_lz_zo" == 1 ]] && [[ "$setup_shims" == 1 ]] \
    && ! grep -q 'rigz' "$uninstall_home/.zshrc" \
    && grep -qx 'export KEEP_ME=1' "$uninstall_home/.zshrc" \
    && [[ ! -e "$uninstall_home/.agents/skills/rigz-cli" && ! -e "$uninstall_home/.claude/skills/rigz-cli" ]]; then
    ok "22. setup writes fifteen shims and the startup block, and the uninstall hooks remove the shims, the block and the bundled skills while keeping user lines"
else
    bad "22. the uninstall hooks left setup artifacts behind" "$(ls -A "$uninstall_home/.local/bin") / $(cat "$uninstall_home/.zshrc")"
fi
rm -rf "$uninstall_home"

# 23. Verify vscode.sh -c fails when only the app-bundle CLI exists, and -i links 'code' onto PATH
code_home="$(mktemp -d)"
bundle_code="$code_home/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
mkdir -p "$(dirname "$bundle_code")"
printf '#!/usr/bin/env bash\nexit 0\n' > "$bundle_code"
chmod +x "$bundle_code"
code_path="$code_home/.local/bin:$(dirname "$(command -v jq)"):/usr/bin:/bin"
code_env=(env -u VSCODE_BIN HOME="$code_home" PATH="$code_path" APPLICATIONS_DIR="$code_home/Applications" VSCODE_SETTINGS_PATH="$vscode_settings")
unlinked_out="$("${code_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -c 2>&1 || true)"
if ! "${code_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -c >/dev/null 2>&1 \
    && [[ "$unlinked_out" == *"'code' is not on PATH"* ]] \
    && "${code_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -i >/dev/null 2>&1 \
    && [[ "$(readlink "$code_home/.local/bin/code")" == "$bundle_code" ]] \
    && ! grep -q "not on PATH" <<<"$("${code_env[@]}" bash "$ROOT/modules/tool-vscode/vscode.sh" -c 2>&1 || true)"; then
    ok "23. modules/tool-vscode/vscode.sh -c flags a 'code' CLI missing from PATH and -i links it into ~/.local/bin"
else
    bad "23. modules/tool-vscode/vscode.sh PATH check or 'code' link failed" "$unlinked_out"
fi
rm -rf "$code_home"

# Winget dry-run previews for obsidian and peazip
out="$("$RIGZ" apps install -k obsidian --dry-run --force 2>&1)"
if [[ "$out" == *"winget.exe install --exact --id Obsidian.Obsidian"* ]]; then ok "obsidian install previews winget.exe install"; else bad "obsidian install preview" "$out"; fi
out="$("$RIGZ" apps install -k peazip --dry-run --force 2>&1)"
if [[ "$out" == *"winget.exe install --exact --id Giorgiotani.Peazip"* ]]; then ok "peazip install previews winget.exe install"; else bad "peazip install preview" "$out"; fi

# 25. Verify unified modules/tool-chrome/chrome.sh (-l, -c, -i, -A, -H, -d, -V, -j) with modules/tool-chrome/data/chrome-extensions.json
fake_chrome_data="$tmp_home/ChromeData"
fake_defaults_dir="$tmp_home/ChromeDefaults"
mkdir -p "$fake_apps/Google Chrome.app/Contents"
mkdir -p "$fake_chrome_data/Default/Extensions/aeblfdkhhhdcdjpifhhbdiojplfjncoa/8.11.0_0"
cat > "$fake_chrome_data/Default/Extensions/aeblfdkhhhdcdjpifhhbdiojplfjncoa/8.11.0_0/manifest.json" <<'EOF'
{
  "name": "1Password – Password Manager",
  "manifest_version": 3,
  "version": "8.11.0",
  "update_url": "https://clients2.google.com/service/update2/crx",
  "permissions": ["storage", "nativeMessaging"]
}
EOF
mkdir -p "$fake_chrome_data/Profile 1/Extensions/zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz/1.0.0_0"
cat > "$fake_chrome_data/Profile 1/Extensions/zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz/1.0.0_0/manifest.json" <<'EOF'
{
  "name": "Sketchy Unpacked Extension",
  "manifest_version": 2,
  "version": "1.0.0",
  "permissions": ["<all_urls>", "cookies", "webRequestBlocking"]
}
EOF

chrome_val_out="$(bash "$ROOT/modules/tool-chrome/chrome.sh" --validate 2>&1)" && chrome_val_rc=0 || chrome_val_rc=$?
chrome_list_json="$(CHROME_DATA_DIR="$fake_chrome_data" bash "$ROOT/modules/tool-chrome/chrome.sh" -l -j)"
chrome_harden_out="$(CHROME_DEFAULTS_MOCK_DIR="$fake_defaults_dir" bash "$ROOT/modules/tool-chrome/chrome.sh" -H 2>&1)"
chrome_check_json="$(APPLICATIONS_DIR="$fake_apps" CHROME_DATA_DIR="$fake_chrome_data" CHROME_DEFAULTS_MOCK_DIR="$fake_defaults_dir" bash "$ROOT/modules/tool-chrome/chrome.sh" -c -j)"
chrome_audit_json="$(CHROME_DATA_DIR="$fake_chrome_data" CHROME_DEFAULTS_MOCK_DIR="$fake_defaults_dir" bash "$ROOT/modules/tool-chrome/chrome.sh" -A -j || true)"
chrome_install_dry="$(CHROME_DATA_DIR="$fake_chrome_data" bash "$ROOT/modules/tool-chrome/chrome.sh" -i -e json-formatter -n 2>&1)"
chrome_dev_dry="$(bash "$ROOT/modules/tool-chrome/chrome.sh" -d http://localhost:3000 -p 9222 -n 2>&1)"

if [[ "$chrome_val_rc" -eq 0 && "$chrome_val_out" == *"valid (6 extensions)"* && "$chrome_harden_out" == *"PasswordManagerEnabled"* ]] \
    && echo "$chrome_list_json" | jq -e '.extensions[] | select(.key == "1password" and .installed == true and .version == "8.11.0")' >/dev/null \
    && echo "$chrome_check_json" | jq -e '.ok == true and (.checks[] | select(.name == "policy:PasswordManagerEnabled" and .status == "pass"))' >/dev/null \
    && echo "$chrome_audit_json" | jq -e '.ok == false and .summary.failures == 1 and (.extensions[] | select(.id == "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz" and .status == "fail"))' >/dev/null \
    && [[ "$chrome_install_dry" == *"bcjindcccaagfpapjjmafapmmgkkhgoa"* ]] \
    && [[ "$chrome_dev_dry" == *"--remote-debugging-address=127.0.0.1"* && "$chrome_dev_dry" == *"--remote-debugging-port=9222"* ]]; then
    ok "25. modules/tool-chrome/chrome.sh (-l, -c, -i, -A, -H, -d, -V, -j) validates modules/tool-chrome/data/chrome-extensions.json, audits profiles, hardens policies, and launches dev profile"
else
    bad "25. modules/tool-chrome/chrome.sh failed" "val=$chrome_val_out list=$chrome_list_json check=$chrome_check_json audit=$chrome_audit_json"
fi

# 26. Verify vscode.sh temporary grants (-t/-r/-d/-y): allow + install, renew, expiry, -x cleanup, and guards
tg_home="$(mktemp -d)"
tg_state="$tg_home/installed.txt"
printf 'anthropic.claude-code@2.1.309\n' > "$tg_state"
tg_code="$tg_home/mock-code"
sed "s#^STATE_FILE=.*#STATE_FILE=\"$tg_state\"#" "$mock_code" > "$tg_code"
chmod +x "$tg_code"
tg_settings="$tg_home/settings.json"
tg_extra="$tg_home/cfg/vscode-extra.json"
printf '{"custom.key":"keep","extensions.allowed":{"manual.pinned":true}}\n' > "$tg_settings"
tg_vsc() { VSCODE_BIN="$tg_code" VSCODE_SETTINGS_PATH="$tg_settings" VSCODE_EXTRA_JSON_PATH="$tg_extra" bash "$ROOT/modules/tool-vscode/vscode.sh" "$@"; }

tg_vsc -t Humao.Rest-Client -r 'debug billing API' -y >/dev/null 2>&1; tg_grant_rc=$?
tg_check="$(tg_vsc -c 2>&1 || true)"
tg_added_first="$(jq -r '.[0].added' "$tg_extra")"
jq '.[0].added = "2000-01-01"' "$tg_extra" > "$tg_extra.tmp" && mv "$tg_extra.tmp" "$tg_extra"
tg_vsc -t humao.rest-client -r 'still needed' -d 90 -y >/dev/null 2>&1
tg_noreason="$(tg_vsc -t foo.bar -y 2>&1 || true)"
tg_curated="$(tg_vsc -t redhat.vscode-yaml -r x -y 2>&1 || true)"
tg_days="$(tg_vsc -t foo.bar -r x -d 91 -y 2>&1 || true)"
tg_nontty="$(tg_vsc -t foo.bar -r x </dev/null 2>&1 || true)"
tg_lonely="$(tg_vsc -r x 2>&1 || true)"
tg_renew_ok=0
if jq -e 'length == 1 and .[0].added == "2000-01-01" and .[0].reason == "still needed" and .[0].id == "humao.rest-client"' "$tg_extra" >/dev/null; then tg_renew_ok=1; fi

# expire the grant: check turns red, -s prunes the allowed key but keeps the extension, -x uncurated drops entry + extension
jq '.[0].expires = "2000-01-02"' "$tg_extra" > "$tg_extra.tmp" && mv "$tg_extra.tmp" "$tg_extra"
tg_expired_check="$(tg_vsc -c 2>&1 || true)"
tg_vsc -s >/dev/null 2>&1
tg_pruned=0
if [[ "$(jq -r '.["extensions.allowed"]["humao.rest-client"] // "gone"' "$tg_settings")" == "gone" ]] && grep -q 'humao.rest-client' "$tg_state"; then tg_pruned=1; fi
tg_vsc -x uncurated >/dev/null 2>&1

# a fresh grant is removed by -x <id>, which also drops its allowed key and entry
tg_vsc -t mikestead.dotenv -r 'env files' -y >/dev/null 2>&1
tg_vsc -x mikestead.dotenv >/dev/null 2>&1

if [[ "$tg_grant_rc" -eq 0 ]] \
    && [[ "$tg_check" == *"Temporary extension allowed: humao.rest-client"* && "$tg_check" == *"debug billing API"* && "$tg_check" != *"Uncurated extension"* ]] \
    && [[ "$tg_added_first" == "$(date -u +%F)" ]] \
    && [[ "$tg_renew_ok" -eq 1 ]] \
    && [[ "$tg_noreason" == *"requires -r"* && "$tg_curated" == *"already curated"* && "$tg_days" == *"1 to 90"* ]] \
    && [[ "$tg_nontty" == *"interactive terminal"* && "$tg_lonely" == *"only apply together with -t"* ]] \
    && [[ "$tg_expired_check" == *"Uncurated extension(s) installed: humao.rest-client (expired grant)"* ]] \
    && [[ "$tg_pruned" -eq 1 ]] \
    && ! grep -q 'humao.rest-client' "$tg_state" && ! grep -q 'mikestead.dotenv' "$tg_state" \
    && [[ "$(jq 'length' "$tg_extra")" -eq 0 ]] \
    && [[ "$(jq -r '.["extensions.allowed"]["manual.pinned"]' "$tg_settings")" == "true" && "$(jq -r '.["custom.key"]' "$tg_settings")" == "keep" ]] \
    && [[ "$(jq -r '.["extensions.allowed"]["mikestead.dotenv"] // "gone"' "$tg_settings")" == "gone" ]]; then
    ok "26. modules/tool-vscode/vscode.sh -t grants, renews, expires, and cleans up temporary uncurated extensions without touching manual settings"
else
    bad "26. modules/tool-vscode/vscode.sh temporary grants failed" "rc=$tg_grant_rc check=$tg_check expired=$tg_expired_check noreason=$tg_noreason curated=$tg_curated days=$tg_days nontty=$tg_nontty lonely=$tg_lonely extra=$(cat "$tg_extra" 2>/dev/null) state=$(cat "$tg_state")"
fi
rm -rf "$tg_home"

printf "tool-and-apps unit tests: %d passed, %d failed\n" "$passed" "$failed"
if [[ "$failed" -gt 0 ]]; then
    exit 1
fi
