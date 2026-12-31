#!/usr/bin/env bash
# Dedicated unit tests for rigz ai (agy, claude, codex, skills, caveman)
# and rigz sbx (doctor, kit-builder, kvm, setup, build, run, verify, stop, clean, prune).
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"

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

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

repo_a="$tmp_dir/repo-a"
repo_b="$tmp_dir/repo-b"
mkdir -p "$repo_a" "$repo_b"
real_repo_b="$(cd "$repo_b" && pwd -P)"
real_repo_a="$(cd "$repo_a" && pwd -P)"
sbx_name_for() { bash -c 'source "$1/lib/common.sh"; sbx_sandbox_name "$2" "$3"' _ "$ROOT" "$1" "$2"; }
n_agy="$(sbx_name_for agy "$real_repo_a")"
n_claude="$(sbx_name_for claude "$real_repo_a")"
n_codex="$(sbx_name_for codex "$real_repo_a")"

# 1. Antigravity persistent sandbox config (-S) + status check (-c) for seatbelt, none, docker
agy_cfg="$tmp_dir/.gemini/antigravity-cli/settings.json"
out_seatbelt="$(HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -S seatbelt -c 2>&1)"
val_seatbelt="$(jq -r '.enableTerminalSandbox' "$agy_cfg")"
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -S none >/dev/null
val_none="$(jq -r '.enableTerminalSandbox' "$agy_cfg")"
out_docker="$(HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -S docker 2>&1)"
val_docker="$(jq -r '.enableTerminalSandbox' "$agy_cfg")"

if [[ "$val_seatbelt" == "true" && "$val_none" == "false" && "$val_docker" == "false" && "$out_docker" == *"rigz sbx run -a agy"* ]] \
    && [[ "$out_seatbelt" == *"enableTerminalSandbox=true"* && ! -e "$tmp_dir/.agy/settings.json" ]]; then
    ok "1. agy.sh -S sets enableTerminalSandbox in ~/.gemini/antigravity-cli/settings.json, -S docker points to sbx, and -c reports it"
else
    bad "1. agy.sh -S / -c failed" "seatbelt=$val_seatbelt none=$val_none docker=$val_docker"
fi

# 2. Claude persistent sandbox config (-S seatbelt / -S none) + dotfile denyWrite protection
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/claude.sh" -S seatbelt >/dev/null
claude_enabled="$(jq -r '.sandbox.enabled' "$tmp_dir/.claude/settings.json")"
claude_deny="$(jq -r '.sandbox.filesystem.denyWrite | join(",")' "$tmp_dir/.claude/settings.json")"
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/claude.sh" -S none >/dev/null
claude_disabled="$(jq -r '.sandbox.enabled' "$tmp_dir/.claude/settings.json")"

if [[ "$claude_enabled" == "true" && "$claude_deny" == *"~/.zshrc"* && "$claude_disabled" == "false" ]]; then
    ok "2. claude.sh -S configures sandbox.enabled and dotfile denyWrite protection in ~/.claude/settings.json"
else
    bad "2. claude.sh -S failed" "enabled=$claude_enabled deny=$claude_deny disabled=$claude_disabled"
fi

# 2b. Claude postinstall stub auto-repair in check_agent_status (-c) via ensure_claude_native_binary (zero postinstall execution)
stub_claude_pkg="$tmp_dir/claude-pkg"
os_plat="linux"; platform_is_macos && os_plat="darwin"
cpu_plat="x64"; [[ "$(platform_arch)" == arm64 ]] && cpu_plat="arm64"
mkdir -p "$stub_claude_pkg/bin" "$stub_claude_pkg/node_modules/@anthropic-ai/claude-code-${os_plat}-${cpu_plat}"
cat > "$stub_claude_pkg/bin/claude" <<'EOF'
#!/bin/sh
echo "Error: claude native binary not installed." >&2
exit 1
EOF
chmod +x "$stub_claude_pkg/bin/claude"
cat > "$stub_claude_pkg/node_modules/@anthropic-ai/claude-code-${os_plat}-${cpu_plat}/claude" <<'EOF'
#!/bin/sh
echo "2.1.318 (Claude Code)"
EOF
chmod +x "$stub_claude_pkg/node_modules/@anthropic-ai/claude-code-${os_plat}-${cpu_plat}/claude"
# The exit codes are kept: a stub that was not repaired ends with 1, and without them the test
# would end there, with no line that says which case it was.
stub_check_rc=0; stub_ver_rc=0
stub_check_out="$(HOME="$tmp_dir" PATH="$stub_claude_pkg/bin:$PATH" RIGZ_DOCTOR_SKIP_SBX=1 bash "$ROOT/modules/ai-launchers/claude.sh" -c 2>&1)" || stub_check_rc=$?
stub_ver_out="$("$stub_claude_pkg/bin/claude" --version 2>&1)" || stub_ver_rc=$?
if [[ "$stub_check_rc" -eq 0 && "$stub_ver_rc" -eq 0 && "$stub_check_out" == *"repaired postinstall native binary"* && "$stub_ver_out" == "2.1.318 (Claude Code)" ]]; then
    ok "2b. claude.sh -c detects npm postinstall stub and directly links native binary without running postinstall scripts"
else
    bad "2b. claude.sh -c postinstall stub repair failed" "check rc=$stub_check_rc: $stub_check_out | version rc=$stub_ver_rc: $stub_ver_out | files: $(find "$stub_claude_pkg" -type f 2>&1 | tr '\n' ' ') | bin/claude: $(head -c 200 "$stub_claude_pkg/bin/claude" 2>&1 | tr '\n' ' ')"
fi

# 3. Codex persistent sandbox config (-S seatbelt / -S none) in ~/.codex/config.toml
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -S seatbelt >/dev/null
codex_seatbelt="$(grep '^sandbox_mode' "$tmp_dir/.codex/config.toml")"
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -S none >/dev/null
codex_none="$(grep '^sandbox_mode' "$tmp_dir/.codex/config.toml")"

if [[ "$codex_seatbelt" == 'sandbox_mode = "workspace-write"' && "$codex_none" == 'sandbox_mode = "danger-full-access"' ]]; then
    ok "3. codex.sh -S updates sandbox_mode idempotently in ~/.codex/config.toml"
else
    bad "3. codex.sh -S failed" "$codex_seatbelt / $codex_none"
fi

# 4. Antigravity on-demand sandbox modes (-s none, -s seatbelt) + multi-repo (-d) via --add-dir
agy_none="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s none -d "$repo_b" -n)"
agy_sb_err="$tmp_dir/agy-sb.err"
agy_sb="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s seatbelt -d "$repo_b:ro" -n 2>"$agy_sb_err")"
antigravity_none="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/antigravity.sh" -s none -d "$repo_b" -n)"

if [[ "$agy_none" == "agy --settings "*"enableTerminalSandbox"*"false"*" --add-dir $real_repo_b" ]] \
    && [[ "$antigravity_none" == "$agy_none" ]] \
    && [[ "$agy_sb" == "agy --sandbox --add-dir $real_repo_b" ]] && grep -q "read-only" "$agy_sb_err" \
    && [[ "$agy_none$agy_sb" != *"SANDBOX_MOUNTS"* && "$agy_none$agy_sb" != *"--include-directories"* ]]; then
    ok "4. agy.sh -s {none,seatbelt} -d resolves realpath, uses --sandbox/--add-dir, and warns that :ro is not enforced"
else
    bad "4. agy.sh -s modes failed" "$agy_none | $agy_sb"
fi

# 5. Antigravity rejects Seatbelt profiles (-P) and missing directories; no 5-directory limit
for i in 1 2 3 4 5 6; do mkdir -p "$tmp_dir/dir-$i"; done
rc_six=0
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s seatbelt \
    -d "$tmp_dir/dir-1" -d "$tmp_dir/dir-2" -d "$tmp_dir/dir-3" \
    -d "$tmp_dir/dir-4" -d "$tmp_dir/dir-5" -d "$tmp_dir/dir-6" -n >/dev/null 2>&1 || rc_six=$?
rc_profile=0
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s seatbelt -P restrictive-open -n >/dev/null 2>&1 || rc_profile=$?
rc_missing=0
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s seatbelt -d "$tmp_dir/does-not-exist:ro" -n >/dev/null 2>&1 || rc_missing=$?

if [[ "$rc_six" -eq 0 && "$rc_profile" -ne 0 && "$rc_missing" -ne 0 ]]; then
    ok "5. agy.sh accepts 6+ extra dirs, rejects -P profiles, and rejects missing paths"
else
    bad "5. agy.sh profile or missing path check failed" "rc6=$rc_six rc_profile=$rc_profile rc_missing=$rc_missing"
fi

# 5b. Codex never passes :ro dirs as --add-dir (it makes them writable); warns when the profile cannot enforce :ro
mkdir -p "$tmp_dir/repo-c"
real_repo_c="$(cd "$tmp_dir/repo-c" && pwd -P)"
codex_sb_err="$tmp_dir/codex-sb.err"
codex_sb="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -s seatbelt -d "$repo_b:ro" -d "$tmp_dir/repo-c" -n 2>"$codex_sb_err")"
codex_none_err="$tmp_dir/codex-none.err"
codex_none_ro="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -s none -d "$repo_b:ro" -n 2>"$codex_none_err")"

if [[ "$codex_sb" == "codex -s workspace-write --add-dir $real_repo_c" && ! -s "$codex_sb_err" ]] \
    && [[ "$codex_none_ro" == "codex -s danger-full-access" ]] && grep -q "read-only" "$codex_none_err"; then
    ok "5b. codex.sh keeps :ro dirs out of --add-dir and warns when danger-full-access cannot enforce :ro"
else
    bad "5b. codex.sh :ro handling failed" "$codex_sb | $codex_none_ro"
fi

# 5c. Codex auth: -l skips when signed in, -m/-l/-L stay passthrough in run mode, -c reports sign-in
stub_bin="$tmp_dir/stub-bin"
mkdir -p "$stub_bin"
cat > "$stub_bin/codex" <<'STUB'
#!/usr/bin/env bash
case "$1 ${2:-}" in
    "login status") [[ -f "$STUB_SIGNED_IN" ]] && { echo "Logged in using ChatGPT"; exit 0; } || { echo "Not logged in"; exit 1; } ;;
    "login --device-auth") touch "$STUB_SIGNED_IN"; echo "device-auth called" ;;
    "logout ") rm -f "$STUB_SIGNED_IN"; echo "logout called" ;;
    *) echo "codex $*" ;;
esac
STUB
chmod +x "$stub_bin/codex"
export STUB_SIGNED_IN="$tmp_dir/signed-in"
rm -f "$STUB_SIGNED_IN"
codex_chk="$(PATH="$stub_bin:$PATH" HOME="$tmp_dir" RIGZ_DOCTOR_SKIP_SBX=1 bash "$ROOT/modules/ai-launchers/codex.sh" -c 2>&1)"
codex_in="$(PATH="$stub_bin:$PATH" HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -l 2>&1)"
codex_again="$(PATH="$stub_bin:$PATH" HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -l 2>&1)"
codex_model="$(cd "$repo_a" && PATH="$stub_bin:$PATH" HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -r -n -m gpt-x -l 2>&1)"
codex_out="$(PATH="$stub_bin:$PATH" HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/codex.sh" -L 2>&1)"
if grep -q "rigz ai codex -l" <<<"$codex_chk" && grep -q "device-auth called" <<<"$codex_in" \
    && grep -q "Already signed in" <<<"$codex_again" && [[ "$codex_model" == "codex -m gpt-x -l" ]] \
    && grep -q "logout called" <<<"$codex_out" && [[ ! -f "$STUB_SIGNED_IN" ]]; then
    ok "5c. codex.sh -l/-L sign in and out, skip when signed in, and keep -m/-l as passthrough in run mode"
else
    bad "5c. codex.sh auth flow failed" "$codex_chk | $codex_in | $codex_again | $codex_model | $codex_out"
fi

# 6. Delegation from rigz ai {agy,claude,codex} -s sbx (and -s docker) to modules/sbx/run.sh
agy_sbx="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s sbx -d "$repo_b:ro" -n -- -p "test")"
agy_dk="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -s docker -d "$repo_b:rw" -n)"
claude_dk="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/claude.sh" -s docker -d "$repo_b:ro" -n)"

if [[ "$agy_sbx" == *"sbx run --name $n_agy $ROOT/modules/sbx/assets/ai-sandbox --kit-arg agent=agy"* && "$agy_sbx" == *"$real_repo_b:ro -- --add-dir $real_repo_b -p test"* ]] \
    && [[ "$agy_dk" == *"sbx run --name $n_agy"* && "$agy_dk" == *"-- --add-dir $real_repo_b"* ]] \
    && [[ "$claude_dk" == *"sbx run --name $n_claude $ROOT/modules/sbx/assets/ai-sandbox --kit-arg agent=claude"* && "$claude_dk" == *"$real_repo_b:ro -- --add-dir $real_repo_b"* ]]; then
    ok "6. rigz ai -s sbx and -s docker (all agents) delegate to modules/sbx/run.sh with two-layer mount bridging"
else
    bad "6. rigz ai -s sbx delegation failed" "$agy_sbx | $agy_dk | $claude_dk"
fi

# 7. modules/sbx/run.sh (-b builtin mode, -e env forwarding, missing :ro path guard)
sbx_builtin="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a codex -b -e FOO=bar -d "$repo_b:ro" -n)"
agy_builtin="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a agy -b -n)"
sbx_missing_rc=0
bash "$ROOT/modules/sbx/run.sh" -a agy -d "$tmp_dir/missing-ro-dir:ro" -n >/dev/null 2>&1 || sbx_missing_rc=$?

if [[ "$sbx_builtin" == *"sbx run --name $n_codex codex -e RTK_TELEMETRY_DISABLED=1 -e FOO=bar"* && "$sbx_builtin" == *"$real_repo_b:ro -- --add-dir $real_repo_b"* && "$sbx_missing_rc" -ne 0 \
    && "$agy_builtin" == *"sbx run --name $n_agy docker.io/sbx/antigravity-kit:latest -e"* ]]; then
    ok "7. modules/sbx/run.sh supports -b builtin mode (agy via Docker's Antigravity kit), -e env vars, and rejects missing :ro paths before sbx decoy prompt"
else
    bad "7. modules/sbx/run.sh builtin or missing path check failed" "$sbx_builtin | $agy_builtin (rc=$sbx_missing_rc)"
fi

# 8. modules/sbx/{doctor,kit-builder,build,verify,stop,clean}.sh dry-run and setup.sh bindings
doc_inst_dry="$(bash "$ROOT/modules/sbx/doctor.sh" -i -n)"
doc_uninst_dry="$(bash "$ROOT/modules/sbx/doctor.sh" -u -n)"
setup_inst_dry="$(bash "$ROOT/modules/sbx/setup.sh" -i -n)"
kb_dry="$(bash "$ROOT/modules/sbx/kit-builder.sh" -n)"
build_dry="$(bash "$ROOT/modules/sbx/build.sh" -t custom/sandbox:dev -n)"
verify_dry="$(cd "$repo_a" && bash "$ROOT/modules/sbx/verify.sh" -a claude -n)"
stop_dry="$(cd "$repo_a" && bash "$ROOT/modules/sbx/stop.sh" -a agy -n)"
clean_dry="$(cd "$repo_a" && bash "$ROOT/modules/sbx/clean.sh" -a all -n)"
cred_file="$tmp_dir/credentials.yaml"
mock_bin="$tmp_dir/mock-bin"
mkdir -p "$mock_bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$mock_bin/sbx"
chmod +x "$mock_bin/sbx"
setup_dry="$(SBX_CREDENTIALS_FILE="$cred_file" bash "$ROOT/modules/sbx/setup.sh" -a agy -r 'op://Private/Key/credential' -n)"
# Bindings merge per service and -x removes only its own block (OP_ACCOUNT skips 1Password routing)
PATH="$mock_bin:$PATH" OP_ACCOUNT=test SBX_CREDENTIALS_FILE="$cred_file" bash "$ROOT/modules/sbx/setup.sh" -a copilot -r 'op://Private/Key/credential' >/dev/null 2>&1
PATH="$mock_bin:$PATH" OP_ACCOUNT=test SBX_CREDENTIALS_FILE="$cred_file" bash "$ROOT/modules/sbx/setup.sh" -a agy -r 'op://Private/Key/credential' >/dev/null 2>&1
PATH="$mock_bin:$PATH" SBX_CREDENTIALS_FILE="$cred_file" bash "$ROOT/modules/sbx/setup.sh" -a copilot -x >/dev/null 2>&1

if [[ "$doc_inst_dry" == *"sbx"* && "$doc_uninst_dry" == *"sbx"* && "$setup_inst_dry" == "$doc_inst_dry" ]] \
    && [[ "$kb_dry" == *"docker buildx create --name sbx-kits --driver docker-container"* ]] \
    && [[ "$build_dry" == *"docker buildx build -f $ROOT/modules/sbx/assets/ai-sandbox/ai-sandbox.yaml -t custom/sandbox:dev"* ]] \
    && [[ "$verify_dry" == *"sbx create --name sbx-verify-claude-"* && "$verify_dry" == *"sbx exec"* ]] \
    && [[ "$stop_dry" == "sbx stop $n_agy" ]] \
    && [[ "$clean_dry" == *"sbx rm -f $n_claude"* && "$clean_dry" == *"sbx rm -f $n_agy"* ]] \
    && [[ "$setup_dry" == *"sbx secret set google --command env OP_BIOMETRIC_UNLOCK_ENABLED=true"*"read --account"*"'op://Private/Key/credential'"* && "$setup_dry" != *"modules/tool-op/op.sh"* ]] \
    && grep -q '^  google:$' "$cred_file" && grep -q 'generativelanguage.googleapis.com' "$cred_file" && ! grep -q 'github' "$cred_file"; then
    ok "8. modules/sbx/{doctor,kit-builder,build,verify,stop,clean,setup}.sh dry-run and credential binding generation pass"
else
    bad "8. sbx lifecycle scripts failed" "$doc_inst_dry | $kb_dry | $build_dry | $verify_dry | $stop_dry | $clean_dry"
fi

# 9. Combined flags on skills.sh (-i -c) and caveman.sh (-i -s) execute both actions in sequence
mock_store="$tmp_dir/sbx-store"
mkdir -p "$tmp_dir/mock-sbx-skills" "$mock_store/rigz-cli" "$mock_store/synced/nested"
touch "$mock_store/rigz-cli/SKILL.md"
cat > "$tmp_dir/mock-sbx-skills/sbx" <<MOCK
#!/usr/bin/env bash
echo "\$*" >> "$tmp_dir/sbx-skills.log"
[[ "\$*" == "skills ls --json" ]] && printf '{"store":"%s","skills":["rigz-cli","synced"]}' "$mock_store"
exit 0
MOCK
chmod +x "$tmp_dir/mock-sbx-skills/sbx"
skills_combo="$(HOME="$tmp_dir" PATH="$tmp_dir/mock-sbx-skills:$PATH" bash "$ROOT/modules/ai-skills/skills.sh" -i -c -s rigz-cli 2>&1)"
caveman_combo="$(HOME="$tmp_dir" bash "$ROOT/modules/ai-caveman/caveman.sh" -i -s 2>&1)"

if [[ "$skills_combo" == *"Installing bundled skills"* && "$skills_combo" == *"Checking bundled skills"* && "$skills_combo" == *"installed in ~/.agents/skills"* ]] \
    && [[ "$caveman_combo" == *"Installing Caveman"* && "$caveman_combo" == *"Caveman Status"* ]] \
    && grep -q "caveman-rules" "$tmp_dir/.gemini/AGENTS.md" && [[ ! -e "$tmp_dir/.agy/skills/rigz-cli" ]] \
    && grep -qx "skills import --force" "$tmp_dir/sbx-skills.log" && grep -qx "skills rm --force synced" "$tmp_dir/sbx-skills.log" \
    && ! grep -q "rm --force rigz-cli" "$tmp_dir/sbx-skills.log" && [[ "$skills_combo" == *"removed 1 non-skill entry"* ]]; then
    ok "9. modules/ai-skills/skills.sh (-i -c, sbx store sync drops non-skill entries) and caveman.sh (-i -s) execute combined flags sequentially"
else
    bad "9. combined flags in skills.sh or caveman.sh failed" "$skills_combo | $caveman_combo"
fi

# 9b. One real copy in ~/.agents/skills: ~/.claude/skills becomes a link (a real directory is migrated,
#     nothing is lost), Codex copies that duplicate it are removed (.system and Codex-only skills stay),
#     a linked ~/.codex/skills is never deleted through, and uninstall keeps the link.
lh="$tmp_dir/home-link"
mkdir -p "$lh/.agents/skills/existing" "$lh/.claude/skills/existing" "$lh/.claude/skills/only-claude" \
    "$lh/.codex/skills/.system" "$lh/.codex/skills/existing" "$lh/.codex/skills/codex-only"
echo agents > "$lh/.agents/skills/existing/SKILL.md"
echo claude > "$lh/.claude/skills/existing/SKILL.md"
echo only > "$lh/.claude/skills/only-claude/SKILL.md"
touch "$lh/.claude/skills/.hidden" "$lh/.codex/skills/.system/marker" "$lh/.codex/skills/codex-only/SKILL.md"
cp -R "$lh/.codex/skills/existing" "$lh/.codex/skills/rigz-cli"
pre_check="$(HOME="$lh" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" -c -s rigz-cli 2>&1 || true)"
link_install="$(HOME="$lh" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" -i -s rigz-cli 2>&1)"
post_check="$(HOME="$lh" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" -c -s rigz-cli 2>&1)"
# shellcheck disable=SC2012  # one generated name; ls gives nothing when there is no backup
backup="$(ls -d "$lh/.claude/skills.pre-link-"* 2>/dev/null | head -1)"
ch="$tmp_dir/home-codex-link"
mkdir -p "$ch/.agents/skills"
ln -s "$ch/.agents/skills" "$ch/.codex-skills-target" && mkdir -p "$ch/.codex" && ln -s "$ch/.agents/skills" "$ch/.codex/skills"
codex_link_out="$(HOME="$ch" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" -i -c -s rigz-cli 2>&1)"
uninstall_out="$(HOME="$lh" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" -u -s rigz-cli 2>&1)"
if [[ "$pre_check" == *"is a separate copy, not a link"* && "$pre_check" == *"Codex loads 1 skill(s) twice"* ]] \
    && [[ -L "$lh/.claude/skills" && "$(readlink -f "$lh/.claude/skills")" == "$(readlink -f "$lh/.agents/skills")" ]] \
    && [[ "$(cat "$lh/.agents/skills/existing/SKILL.md")" == agents && -f "$lh/.agents/skills/only-claude/SKILL.md" && -e "$lh/.agents/skills/.hidden" ]] \
    && [[ -n "$backup" && "$(cat "$backup/existing/SKILL.md")" == claude ]] \
    && [[ ! -e "$lh/.codex/skills/rigz-cli" && ! -e "$lh/.codex/skills/existing" && -f "$lh/.codex/skills/.system/marker" && -f "$lh/.codex/skills/codex-only/SKILL.md" ]] \
    && [[ "$link_install" == *"moved 2 entries"* && "$link_install" == *"Removed 2 duplicate copies"* ]] \
    && [[ "$post_check" == *"~/.claude/skills -> ~/.agents/skills"* && "$post_check" != *"twice"* ]] \
    && [[ -f "$ch/.agents/skills/rigz-cli/SKILL.md" && "$codex_link_out" == *"~/.codex/skills is a symlink"* ]] \
    && [[ -L "$lh/.claude/skills" && ! -e "$lh/.agents/skills/rigz-cli" && -f "$lh/.agents/skills/existing/SKILL.md" && "$uninstall_out" == *"Removed rigz-cli"* ]]; then
    ok "9b. skills.sh keeps one copy in ~/.agents/skills: links ~/.claude/skills (migrating a real dir to a backup), drops Codex duplicates, never deletes through a link"
else
    bad "9b. skills.sh link / Codex-duplicate handling failed" "pre: $pre_check | install: $link_install | post: $post_check | codex-link: $codex_link_out | uninstall: $uninstall_out | backup: $backup"
fi

# ── 10. Run-mode auto-forwarding (`s-<agent>` / `sbx-<agent>` ergonomics without `--`) ──
s_claude_auto="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/claude.sh" -r -s seatbelt -d "$repo_b" --resume -p 'fix bug' -n)"
sbx_agy_auto="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/agy.sh" -r -s sbx -d "$repo_b:ro" -p 'audit repo' -n)"

if [[ "$s_claude_auto" == *"--add-dir $real_repo_b --resume -p fix\\ bug"* ]] \
    && [[ "$sbx_agy_auto" == *"$real_repo_b:ro -- --add-dir $real_repo_b -p audit repo"* ]]; then
    ok "10. s-<agent> and sbx-<agent> run mode auto-forwards agent flags (--resume, -p) without requiring '--'"
else
    bad "10. run-mode auto-forwarding failed" "$s_claude_auto | $sbx_agy_auto"
fi

# ── 10b. GitHub Copilot CLI: -S/-c config, -s modes, -P rejection, sbx delegation, Caveman rule ──
cp_cfg="$tmp_dir/.copilot/settings.json"
cp_out="$(HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/copilot.sh" -S seatbelt -c 2>&1)"
cp_on="$(jq -r '.sandbox.enabled' "$cp_cfg")"
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/copilot.sh" -S none >/dev/null
cp_off="$(jq -r '.sandbox.enabled' "$cp_cfg")"
cp_none="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/copilot.sh" -s none -d "$repo_b" -n)"
cp_sb="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/copilot.sh" -r -s seatbelt -d "$repo_b:ro" --resume -n 2>"$tmp_dir/cp-sb.err")"
cp_sbx="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/copilot.sh" -s sbx -d "$repo_b:ro" -n -- -p "test")"
cp_profile_rc=0
HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/copilot.sh" -s seatbelt -P workspace-write -n >/dev/null 2>&1 || cp_profile_rc=$?

if [[ "$cp_on" == "true" && "$cp_off" == "false" && "$cp_out" == *"sandbox.enabled=true"* ]] \
    && [[ "$cp_none" == "copilot --no-sandbox --add-dir $real_repo_b" ]] \
    && [[ "$cp_sb" == "copilot --sandbox --add-dir $real_repo_b --resume" ]] && grep -q "read-only" "$tmp_dir/cp-sb.err" \
    && [[ "$cp_sbx" == *"--kit-arg agent=copilot"* && "$cp_sbx" == *"$real_repo_b:ro -- --add-dir $real_repo_b -p test"* ]] \
    && [[ "$cp_profile_rc" -ne 0 ]] \
    && grep -q "caveman-rules" "$tmp_dir/.copilot/copilot-instructions.md"; then
    ok "10b. copilot.sh -S/-c set sandbox.enabled, -s uses --sandbox/--no-sandbox/--add-dir, rejects -P, delegates sbx, and Caveman writes copilot-instructions.md"
else
    bad "10b. copilot.sh failed" "on=$cp_on off=$cp_off | $cp_none | $cp_sb | $cp_sbx | rc=$cp_profile_rc"
fi

# ── 11. Live macOS Seatbelt (/usr/bin/sandbox-exec) kernel integration tests ──
claude_ro_dry="$(cd "$repo_a" && HOME="$tmp_dir" bash "$ROOT/modules/ai-launchers/claude.sh" -r -s seatbelt -d "$repo_b:ro" -n)"
if [[ "$claude_ro_dry" == *"denyWrite"* && "$claude_ro_dry" == *"$real_repo_b"* ]]; then
    ok "11a. claude.sh -s seatbelt with -d :ro adds canonical read-only path to filesystem.denyWrite"
else
    bad "11a. claude.sh -s seatbelt missing :ro path in filesystem.denyWrite" "$claude_ro_dry"
fi

if [[ -x /usr/bin/sandbox-exec ]] && /usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; then
    probe_root="$(mktemp -d "$HOME/.cache/rigz-seatbelt-test.XXXXXX")"
    repo_ro="$probe_root/repo-ro"
    unlisted_dir="$probe_root/unlisted-dir"
    probe_work="$probe_root/repo-a"
    probe_rw="$probe_root/repo-b"
    nested_ro="$probe_work/vendor-ro"
    probe_home="$probe_root/home"
    mkdir -p "$repo_ro" "$unlisted_dir" "$probe_work" "$probe_rw" "$nested_ro" "$probe_home/.ssh"
    touch "$probe_home/.zshrc"

    # Source agent-runner.sh in a subshell to build the Seatbelt profile and execute real kernel write probes
    sb_profile="$(
        # shellcheck disable=SC1091
        source "$ROOT/modules/ai-launchers/lib/agent-runner.sh"
        HOME="$probe_home" build_seatbelt_profile "$probe_work" "$probe_rw:rw" "$repo_ro:ro" "$nested_ro:ro"
    )"

    live_probe="$(
        /usr/bin/sandbox-exec -p "$sb_profile" /bin/sh -c "
            touch '$probe_work/allowed-work' 2>/dev/null && echo 'WORK=ALLOWED' || echo 'WORK=BLOCKED'
            touch '$probe_rw/allowed-rw' 2>/dev/null && echo 'RW=ALLOWED' || echo 'RW=BLOCKED'
            mktemp -d >/dev/null 2>&1 && echo 'TMPDIR=ALLOWED' || echo 'TMPDIR=BLOCKED'
            touch '$repo_ro/forbidden-ro' 2>/dev/null && echo 'RO=ALLOWED' || echo 'RO=BLOCKED'
            touch '$nested_ro/forbidden-nested' 2>/dev/null && echo 'NESTED_RO=ALLOWED' || echo 'NESTED_RO=BLOCKED'
            touch '$unlisted_dir/forbidden-unlisted' 2>/dev/null && echo 'UNLISTED=ALLOWED' || echo 'UNLISTED=BLOCKED'
            echo pwn >> '$probe_home/.zshrc' 2>/dev/null && echo 'ZSHRC=ALLOWED' || echo 'ZSHRC=BLOCKED'
            touch '$probe_home/.ssh/authorized_keys' 2>/dev/null && echo 'SSH=ALLOWED' || echo 'SSH=BLOCKED'
        " 2>&1
    )"
    rm -rf "$probe_root"

    if [[ "$live_probe" == *"WORK=ALLOWED"* \
        && "$live_probe" == *"RW=ALLOWED"* \
        && "$live_probe" == *"TMPDIR=ALLOWED"* \
        && "$live_probe" == *"RO=BLOCKED"* \
        && "$live_probe" == *"NESTED_RO=BLOCKED"* \
        && "$live_probe" == *"UNLISTED=BLOCKED"* \
        && "$live_probe" == *"ZSHRC=BLOCKED"* \
        && "$live_probe" == *"SSH=BLOCKED"* ]]; then
        ok "11b. live Seatbelt kernel (/usr/bin/sandbox-exec) allows \$PWD + :rw + TMPDIR and blocks :ro, nested :ro, unlisted dirs, ~/.zshrc, and ~/.ssh"
    else
        bad "11b. live Seatbelt kernel enforcement failed" "$live_probe"
    fi
else
    ok "11b. live Seatbelt kernel (/usr/bin/sandbox-exec) skipped (sandbox_apply not permitted in subshell or unsupported)"
fi

# 10d. Keyless default kit; -H adds the host-auth mixin; -b -H is rejected; agy key wiring uses GEMINI_API_KEY
host_auth_dry="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a codex -H -n)"
builtin_host_auth_rc=0
(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a claude -b -H -n) >/dev/null 2>&1 || builtin_host_auth_rc=$?
claude_host_dry="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a claude -H -n)"
mock_secrets="$tmp_dir/mock-secrets"
mkdir -p "$mock_secrets"
printf '#!/usr/bin/env bash\n[[ "$*" == "secret ls --json" ]] && echo '"'"'{"secrets":[{"name":"anthropic"}]}'"'"'\nexit 0\n' > "$mock_secrets/sbx"
chmod +x "$mock_secrets/sbx"
no_secret_rc=0
(cd "$repo_a" && PATH="$mock_secrets:$PATH" bash "$ROOT/modules/sbx/run.sh" -a agy -H) >/dev/null 2>&1 || no_secret_rc=$?
mock_empty="$tmp_dir/mock-empty"
mkdir -p "$mock_empty"
printf '#!/usr/bin/env bash\n[[ "$*" == "secret ls --json" ]] && echo '"'"'{"secrets":[]}'"'"'\n[[ "$1" == run ]] && echo "$*"\nexit 0\n' > "$mock_empty/sbx"
chmod +x "$mock_empty/sbx"
claude_oauth_out="$(cd "$repo_a" && PATH="$mock_empty:$PATH" bash "$ROOT/modules/sbx/run.sh" -a claude -H 2>/dev/null || true)"
mock_captured="$tmp_dir/mock-captured"
mkdir -p "$mock_captured"
printf '#!/usr/bin/env bash\n[[ "$*" == "secret ls --json" ]] && echo '"'"'{"secrets":[{"name":"anthropic","secret":"(oauth configured)"}]}'"'"'\n[[ "$1" == run ]] && echo "$*"\nexit 0\n' > "$mock_captured/sbx"
chmod +x "$mock_captured/sbx"
claude_captured_out="$(cd "$repo_a" && PATH="$mock_captured:$PATH" bash "$ROOT/modules/sbx/run.sh" -a claude -H 2>/dev/null || true)"
mock_existing="$tmp_dir/mock-existing"
mkdir -p "$mock_existing"
printf '#!/usr/bin/env bash\n[[ "$*" == "ls --json" ]] && echo "{\\"vms\\":[{\\"name\\":\\"$SBX_TEST_NAME\\"}]}"\n[[ "$1" == run ]] && echo "$*"\nexit 0\n' > "$mock_existing/sbx"
chmod +x "$mock_existing/sbx"
existing_name="$(cd "$repo_a" && bash -c 'source "$1/lib/common.sh"; sbx_sandbox_name claude "$(pwd -P)"' _ "$ROOT")"
claude_existing_out="$(cd "$repo_a" && SBX_TEST_NAME="$existing_name" PATH="$mock_existing:$PATH" bash "$ROOT/modules/sbx/run.sh" -a claude -H 2>/dev/null || true)"
if [[ "$host_auth_dry" == *"$ROOT/modules/sbx/assets/ai-sandbox --kit-arg agent=codex --kit $ROOT/modules/sbx/assets/ai-sandbox-host-auth/codex-key"* && "$builtin_host_auth_rc" -ne 0 ]] \
    && [[ "$claude_host_dry" == *"--kit $ROOT/modules/sbx/assets/ai-sandbox-host-auth/claude-token"* && "$no_secret_rc" -ne 0 ]] \
    && [[ "$claude_oauth_out" == *"--kit $ROOT/modules/sbx/assets/ai-sandbox-host-auth/claude-oauth"* ]] \
    && [[ "$claude_captured_out" == *"--kit $ROOT/modules/sbx/assets/ai-sandbox-host-auth/claude-oauth"* ]] \
    && [[ "$claude_existing_out" == *"run --name $existing_name"* && "$claude_existing_out" != *"--kit "* ]] \
    && grep -q 'tokenEndpoint:' "$ROOT/modules/sbx/assets/ai-sandbox-host-auth/claude-oauth/claude-oauth.yaml" \
    && ! grep -q 'credential@1' "$ROOT/modules/sbx/assets/ai-sandbox/ai-sandbox.yaml" \
    && grep -q '^kind: mixin' "$ROOT/modules/sbx/assets/ai-sandbox-host-auth/agy-key/agy-key.yaml" \
    && grep -q 'name: GEMINI_API_KEY' "$ROOT/modules/sbx/assets/ai-sandbox-host-auth/agy-key/agy-key.yaml" \
    && grep -q 'name: CLAUDE_CODE_OAUTH_TOKEN' "$ROOT/modules/sbx/assets/ai-sandbox-host-auth/claude-token/claude-token.yaml" \
    && ! grep -rq 'AGY_API_KEY' "$ROOT/modules/sbx/assets/ai-sandbox-host-auth"; then
    ok "10d. sbx kit is credential-free by default; -H adds the per-agent host-auth mixin (claude-token preferred, claude-oauth for /login and captured logins, none on re-attach, GEMINI_API_KEY for agy) and fails without a stored secret; -b -H is rejected"
else
    bad "10d. host-auth mixin wiring failed" "$host_auth_dry (rc=$builtin_host_auth_rc) | captured: $claude_captured_out | existing: $claude_existing_out"
fi

# 10e. -Y maps to each agent's skip-permissions flag; the kit pins every tool version
yolo_claude="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a claude -Y -n -- --resume)"
yolo_codex="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a codex -Y -n)"
yolo_copilot="$(cd "$repo_a" && bash "$ROOT/modules/sbx/run.sh" -a copilot -Y -n)"
kit_df="$ROOT/modules/sbx/assets/ai-sandbox/ai-sandbox.dockerfile"
if [[ "$yolo_claude" == *" -- --dangerously-skip-permissions --resume" && "$yolo_codex" == *" -- --dangerously-bypass-approvals-and-sandbox" && "$yolo_copilot" == *" -- --yolo" ]] \
    && ! grep -qE '@latest|refs/heads/' "$kit_df" \
    && [[ "$(grep -cE '^ARG (CODEX|COPILOT|AGY|RTK)_VERSION=[^[:space:]]+$' "$kit_df")" -eq 4 ]]; then
    ok "10e. sbx run -Y maps to each agent's skip-permissions flag and the kit pins Codex, Copilot, agy, and RTK"
else
    bad "10e. -Y mapping or kit version pins failed" "$yolo_claude | $yolo_codex | $yolo_copilot"
fi

# 10c. Sandbox names: same folder name in two paths never collides; names are sanitized
mkdir -p "$tmp_dir/work/API Server" "$tmp_dir/oss/API Server"
name_work="$(sbx_name_for agy "$tmp_dir/work/API Server")"
name_oss="$(sbx_name_for agy "$tmp_dir/oss/API Server")"
if [[ "$name_work" != "$name_oss" && "$name_work" =~ ^sbx-agy-api-server-[0-9a-f]{6}$ && "$name_oss" =~ ^sbx-agy-api-server-[0-9a-f]{6}$ ]] \
    && [[ "$name_work" == "$(sbx_name_for agy "$tmp_dir/work/API Server")" ]]; then
    ok "10c. sbx_sandbox_name is stable, sanitized, and unique per workspace path"
else
    bad "10c. sbx_sandbox_name collision or format check failed" "$name_work | $name_oss"
fi

# 11. sbx kit: Caveman rule matches caveman.sh, explicit per-agent context profiles, skill store links, RTK hooks
kit_dir="$ROOT/modules/sbx/assets/ai-sandbox"
caveman_body="$(bash -c 'eval "$(sed -n "/^get_caveman_rule_body()/,/^}/p" "$1")"; get_caveman_rule_body' _ "$ROOT/modules/ai-caveman/caveman.sh")"
if [[ "$caveman_body" == "$(cat "$kit_dir/caveman.md")" ]] \
    && grep -q 'directory: /home/agent/.claude' "$kit_dir/ai-sandbox.yaml" \
    && grep -q 'directory: /home/agent/.copilot' "$kit_dir/ai-sandbox.yaml" \
    && [[ "$(grep -c 'com.docker.sandbox/agent-skills@1' "$kit_dir/ai-sandbox.yaml")" -eq 3 ]] \
    && grep -q 'caveman.md /home/agent/.gemini/AGENTS.md' "$kit_dir/ai-sandbox.dockerfile" \
    && grep -q 'rtk init -g --copilot' "$kit_dir/ai-sandbox.dockerfile"; then
    ok "11. sbx kit bakes the caveman.sh rule, writes per-agent context profiles, links 3 skill dirs, and wires RTK hooks"
else
    bad "11. sbx kit Caveman/context/skills wiring drifted (regenerate modules/sbx/assets/ai-sandbox/caveman.md from modules/ai-caveman/caveman.sh)" ""
fi

# 12-14. rigz sbx kvm: a temp file stands in for /dev/kvm, and sudo, setfacl and getfacl are stand-ins.
# /dev/kvm is a device of Linux: on macOS the three cases are skipped by name. So they are for
# root, who opens a file of mode 000 and so can never be the user without access.
if platform_is_linux && [[ "$(id -u)" -eq 0 ]]; then
    printf "  ⏭ 12-14. rigz sbx kvm (skipped, needs a user other than root)\n"
elif platform_is_linux; then
kvm_bin="$tmp_dir/kvm-bin"; mkdir -p "$kvm_bin"
kvm_dev="$tmp_dir/kvm-device"; : >"$kvm_dev"; chmod 000 "$kvm_dev"
kvm_user="${USER:-$(id -un)}"
cat >"$kvm_bin/sudo" <<'FAKE'
#!/usr/bin/env bash
# "-n true" asks whether sudo can run without a password; the command itself comes as "-n -- <command>".
if [ "$1 ${2:-}" = "-n true" ]; then exit "${FAKE_SUDO_N:-0}"; fi
[ "$1" = "-n" ] && shift
[ "$1" = "--" ] && shift
printf 'sudo %s\n' "$*" >>"$FAKE_KVM_LOG"
exec "$@"
FAKE
cat >"$kvm_bin/setfacl" <<'FAKE'
#!/usr/bin/env bash
[ "${FAKE_SETFACL_NOOP:-0}" = 1 ] && exit 0
for f in "$@"; do :; done
case "$1" in
    -m) chmod 600 "$f"; : >"$f.acl" ;;
    -x) chmod 000 "$f"; rm -f "$f.acl" ;;
esac
FAKE
cat >"$kvm_bin/getfacl" <<'FAKE'
#!/usr/bin/env bash
[ -e "$1.acl" ] && echo "user:${USER:-$(id -un)}:rw-"
exit 0
FAKE
chmod +x "$kvm_bin"/*
# kvm.sh passes each command for root to rigz; tests/shell/rigz-step.sh stands in for the binary.
kvm() { PATH="$kvm_bin:$PATH" RIGZ_BIN="$ROOT/tests/shell/rigz-step.sh" RIGZ_KVM_DEVICE="$kvm_dev" FAKE_KVM_LOG="$tmp_dir/kvm.log" bash "$ROOT/modules/sbx/kvm.sh" "$@"; }

kvm_none_rc=0; kvm_none="$(kvm 2>&1)" || kvm_none_rc=$?
kvm_absent_rc=0; kvm_absent="$(RIGZ_KVM_DEVICE="$tmp_dir/no-such-device" bash "$ROOT/modules/sbx/kvm.sh" 2>&1)" || kvm_absent_rc=$?
printf '#!/bin/sh\necho "kvm:x:108:%s"\n' "$kvm_user" >"$kvm_bin/getent"; chmod +x "$kvm_bin/getent"
kvm_pending="$(kvm 2>&1 || true)"
rm -f "$kvm_bin/getent"
if [[ "$kvm_none_rc" -eq 1 && "$kvm_none" == *"cannot open"*"rigz sbx kvm -g"*"usermod -aG kvm"* \
    && "$kvm_absent_rc" -eq 1 && "$kvm_absent" == *"does not exist"* \
    && "$kvm_pending" == *"this shell was started before that"* && "$kvm_pending" != *"rigz sbx kvm -g"* ]]; then
    ok "12. rigz sbx kvm reports no access with both ways to get it, a missing device, and a group membership that needs a new shell"
else
    bad "12. rigz sbx kvm check failed" "none=$kvm_none absent=$kvm_absent pending=$kvm_pending"
fi

kvm_dry="$(kvm -g -n 2>&1)"
kvm_notty_rc=0; kvm_notty="$(FAKE_SUDO_N=1 kvm -g </dev/null 2>&1)" || kvm_notty_rc=$?
kvm_still_closed=0; [[ -r "$kvm_dev" ]] || kvm_still_closed=1
kvm_noop_rc=0; kvm_noop="$(FAKE_SETFACL_NOOP=1 kvm -g </dev/null 2>&1)" || kvm_noop_rc=$?
kvm_grant_rc=0; kvm_grant="$(kvm -g </dev/null 2>&1)" || kvm_grant_rc=$?
kvm_after_rc=0; kvm_after="$(kvm 2>&1)" || kvm_after_rc=$?
kvm_again="$(kvm -g </dev/null 2>&1)"
if [[ "$kvm_dry" == *"sudo setfacl -m u:$kvm_user:rw $kvm_dev"* && "$kvm_still_closed" -eq 1 \
    && "$kvm_notty_rc" -eq 3 && "$kvm_notty" == *"Run this in your own terminal"*"sudo setfacl -m u:$kvm_user:rw $kvm_dev"* \
    && "$kvm_noop_rc" -eq 1 && "$kvm_noop" == *"still cannot open"* \
    && "$kvm_grant_rc" -eq 0 && "$kvm_grant" == *"Granted"* && "$(cat "$tmp_dir/kvm.log")" == *"sudo setfacl -m u:$kvm_user:rw $kvm_dev"* \
    && "$kvm_after_rc" -eq 0 && "$kvm_after" == *"temporary grant"*"rigz sbx kvm -r"* && "$kvm_again" == *"can already use"* ]]; then
    ok "13. rigz sbx kvm -g prints the command on a dry run, hands it over with exit 3 when sudo cannot ask, verifies the result, and grants once"
else
    bad "13. rigz sbx kvm -g failed" "dry=$kvm_dry notty=$kvm_notty($kvm_notty_rc) noop=$kvm_noop($kvm_noop_rc) grant=$kvm_grant after=$kvm_after again=$kvm_again"
fi

kvm_rev_dry="$(kvm -r -n 2>&1)"
kvm_rev_rc=0; kvm_rev="$(kvm -r </dev/null 2>&1)" || kvm_rev_rc=$?
kvm_rev_after_rc=0; kvm -c >/dev/null 2>&1 || kvm_rev_after_rc=$?
kvm_rev_again="$(kvm -r </dev/null 2>&1)"
rm -f "$kvm_bin/setfacl"
kvm_noacl_rc=0; kvm_noacl="$(PATH="$kvm_bin:/usr/bin:/bin" RIGZ_KVM_DEVICE="$kvm_dev" bash "$ROOT/modules/sbx/kvm.sh" -g </dev/null 2>&1)" || kvm_noacl_rc=$?
kvm_bad_rc=0; kvm -x >/dev/null 2>&1 || kvm_bad_rc=$?
if [[ "$kvm_rev_dry" == *"sudo setfacl -x u:$kvm_user $kvm_dev"* && "$kvm_rev_rc" -eq 0 && "$kvm_rev" == *"Removed"* \
    && "$kvm_rev_after_rc" -eq 1 && "$kvm_rev_again" == *"No temporary grant"* && "$kvm_bad_rc" -eq 2 ]] \
    && { command -v setfacl >/dev/null 2>&1 || [[ "$kvm_noacl_rc" -eq 1 && "$kvm_noacl" == *"sudo apt install acl"* ]]; }; then
    ok "14. rigz sbx kvm -r removes the grant and says so when there is none; a missing setfacl names the package; an unknown flag exits 2"
else
    bad "14. rigz sbx kvm -r failed" "dry=$kvm_rev_dry rev=$kvm_rev($kvm_rev_rc) after=$kvm_rev_after_rc again=$kvm_rev_again noacl=$kvm_noacl($kvm_noacl_rc)"
fi

else
    printf "  ⏭ 12-14. rigz sbx kvm (skipped, needs Linux)\n"
fi

# 15. rigz sbx doctor reports a missing Docker sign-in of sbx, and does not call the policy missing then.
doc_bin="$tmp_dir/doc-bin"; mkdir -p "$doc_bin"
# docker buildx inspect fails after it printed, as the real one does under a terminal when its
# reader stops early: the doctor must still name the builder and go on.
printf '#!/bin/sh\nif [ "$1 $2" = "buildx inspect" ]; then echo "Name: default"; exit 255; fi\nexit 0\n' >"$doc_bin/docker"
printf '#!/bin/sh\nexit 0\n' >"$doc_bin/op"
cat >"$doc_bin/sbx" <<'FAKE'
#!/usr/bin/env bash
case "$1 ${2:-}" in
    "diagnose --json")
        case "${FAKE_AUTH:-pass}" in
            none) echo '{"checks":[{"name":"Daemon","status":"pass","message":"healthy"}]}' ;;
            *) printf '{"checks":[{"name":"Daemon","status":"pass","message":"healthy"},{"name":"Virtualization","status":"%s","message":"not accessible"},{"name":"Authentication","status":"%s","message":"x"}]}\n' "${FAKE_VIRT:-pass}" "$FAKE_AUTH" ;;
        esac ;;
    "ls "*) if [ "${FAKE_LS_SIGNED_OUT:-0}" = 1 ]; then echo "error: not signed in to Docker" >&2; echo "  try: sbx login" >&2; exit 1; fi; echo "No sandboxes found" ;;
    "policy ls") echo '{"rules":[{"resource_type":"network","applies_to":"all"}]}' ;;
    "version --json") echo '{"client":{"version":"v0.51.0"}}' ;;
    "skills ls") echo '{"skills":[]}' ;;
esac
exit 0
FAKE
chmod +x "$doc_bin"/*
doctor() { PATH="$doc_bin:$PATH" bash "$ROOT/modules/sbx/doctor.sh" 2>&1 || true; }
doc_in="$(FAKE_AUTH=pass doctor)"
doc_out="$(FAKE_AUTH=fail doctor)"
doc_probe="$(FAKE_AUTH=none FAKE_LS_SIGNED_OUT=1 doctor)"
doc_probe_in="$(FAKE_AUTH=none doctor)"
doc_virt="$(FAKE_AUTH=pass FAKE_VIRT=fail doctor)"
if [[ "$doc_in" == *"builder 'default' can export OCI"* && "$doc_in" == *"sbx login"*"signed in to Docker"* && "$doc_in" == *"global network policy initialized"* \
    && "$doc_out" == *"not signed in to Docker"*"run in your own terminal: sbx login"* && "$doc_out" == *"policy"*"not checked"* \
    && "$doc_out" != *"MISSING → run: sbx policy init"* && "$doc_out" == *"Fix the items marked above"* \
    && "$doc_probe" == *"not signed in to Docker"* && "$doc_probe_in" == *"signed in to Docker"* && "$doc_probe_in" != *"not signed in"* \
    && "$doc_virt" == *"Virtualization: not accessible"* ]] \
    && { if platform_is_linux; then [[ "$doc_virt" == *"rigz sbx kvm"* ]]; else [[ "$doc_virt" != *"rigz sbx kvm"* ]]; fi; }; then
    ok "15. rigz sbx doctor survives a failing docker buildx inspect, reports the Docker sign-in of sbx (from diagnose, or from sbx ls when diagnose skips it) and points a KVM failure to rigz sbx kvm"
else
    bad "15. rigz sbx doctor sign-in or KVM hint failed" "in=$doc_in out=$doc_out probe=$doc_probe virt=$doc_virt"
fi

# 16. rigz ai rtk -S prints one line per agent (rtk init repeats a long report every run), passes
#     --agent claude so a terminal never gets rtk's agent menu, and shows the report only on failure.
rtk_home="$tmp_dir/rtk-home"
rtk_bin="$tmp_dir/rtk-bin"
mkdir -p "$rtk_home/.claude" "$rtk_bin"
cat > "$rtk_bin/rtk" <<'EOF'
#!/usr/bin/env bash
echo "rtk args: $*" >> "$RTK_ARGS_LOG"
echo "RTK hook registered (global). Restart Claude Code. Test with: git status"
if [[ -n "${RTK_FAIL_COPILOT:-}" && "$*" == *--copilot* ]]; then echo "copilot: permission denied"; exit 3; fi
exit 0
EOF
chmod +x "$rtk_bin/rtk"
rtk_ok="$(HOME="$rtk_home" PATH="$rtk_bin:$PATH" RTK_ARGS_LOG="$tmp_dir/rtk-args" bash "$ROOT/modules/ai-rtk/rtk.sh" -S 2>&1)"
rtk_rc=0
rtk_fail="$(HOME="$rtk_home" PATH="$rtk_bin:$PATH" RTK_ARGS_LOG="$tmp_dir/rtk-args" RTK_FAIL_COPILOT=1 bash "$ROOT/modules/ai-rtk/rtk.sh" -S 2>&1)" || rtk_rc=$?
if [[ "$rtk_ok" == *"Claude Code (.claude)"*"hook configured"* && "$rtk_ok" == *"Copilot CLI"*"hook configured"* \
    && "$rtk_ok" != *"RTK hook registered"* \
    && "$(grep -c 'rtk args: init -g --auto-patch --agent claude' "$tmp_dir/rtk-args")" -ge 1 \
    && "$rtk_rc" -ne 0 && "$rtk_fail" == *"Copilot CLI"*"rtk init failed (exit 3)"* && "$rtk_fail" == *"copilot: permission denied"* ]]; then
    ok "16. rigz ai rtk -S prints one line per agent, passes --agent claude, and shows rtk's report only when it fails"
else
    bad "16. rigz ai rtk -S output" "ok=$rtk_ok / rc=$rtk_rc fail=$rtk_fail"
fi

printf "ai-and-sbx unit tests: %d passed, %d failed\n" "$passed" "$failed"
if [[ "$failed" -gt 0 ]]; then
    exit 1
fi
