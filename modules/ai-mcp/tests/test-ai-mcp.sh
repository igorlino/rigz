#!/usr/bin/env bash
# Offline unit tests for rigz ai mcp (modules/ai-mcp/mcp.sh), modules/ai-mcp/data/mcp.json, and optional skills in
# modules/ai-skills/skills.sh. Agent CLIs are stubs that fail, so removal exercises the config-file fallback.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
MCP="$ROOT/modules/ai-mcp/mcp.sh"
SKILLS="$ROOT/modules/ai-skills/skills.sh"
MANIFEST="$ROOT/modules/ai-mcp/data/mcp.json"

passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Stub agent CLIs on PATH: present for detection, but every subcommand fails.
stubs="$tmp/stubs"
mkdir -p "$stubs"
for a in claude codex copilot agy; do
    printf '#!/bin/sh\nexit 1\n' >"$stubs/$a"
    chmod +x "$stubs/$a"
done
# mcp.sh only asks whether node, npm and npx are there before it does anything. Stand-ins keep
# the cases the same on a machine without Node.js; a case that runs one of them brings its own.
for a in node npm npx; do
    printf '#!/bin/sh\nexit 0\n' >"$stubs/$a"
    chmod +x "$stubs/$a"
done

pin="$(jq -r '.bundles.camoufox | "\(.package)@\(.version)"' "$MANIFEST")"

# 1. Manifest: exact versions, sha512 integrity, an optional skill (bundled in skills/, or external), registry values in sync
manifest_errors=""
while IFS= read -r b; do
    ver="$(jq -r --arg b "$b" '.bundles[$b].version' "$MANIFEST")"
    integ="$(jq -r --arg b "$b" '.bundles[$b].integrity' "$MANIFEST")"
    skill="$(jq -r --arg b "$b" '.bundles[$b].skill' "$MANIFEST")"
    [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || manifest_errors+=" $b:version=$ver"
    [[ "$integ" == sha512-* ]] || manifest_errors+=" $b:integrity"
    # A container section pins its image by digest and says which release the digest is for.
    cimg="$(jq -r --arg b "$b" '.bundles[$b].container.image // empty' "$MANIFEST")"
    if [[ -n "$cimg" ]]; then
        [[ "$cimg" =~ @sha256:[0-9a-f]{64}$ ]] || manifest_errors+=" $b:container.image is not pinned by digest"
        [[ "$(jq -r --arg b "$b" '.bundles[$b].container.version // empty' "$MANIFEST")" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || manifest_errors+=" $b:container.version"
        [[ "$(jq -r --arg b "$b" '.bundles[$b].container.platform // "linux/amd64"' "$MANIFEST")" =~ ^[a-z0-9]+/[a-z0-9]+(/[a-z0-9.]+)?$ ]] || manifest_errors+=" $b:container.platform"
    fi
    # The bundle's skill must be optional, so that nothing installs it without the bundle:
    # a bundled skill by its metadata.scope, an external one by its entry in external-skills.json.
    grep -qE '^[[:space:]]+scope:[[:space:]]*optional[[:space:]]*$' "$ROOT/skills/$skill/SKILL.md" "$ROOT"/modules/*/skills/"$skill"/SKILL.md 2>/dev/null \
        || jq -e --arg s "$skill" '.skills[] | select(.name == $s and .optional == true)' "$ROOT/modules/ai-skills/data/external-skills.json" >/dev/null 2>&1 \
        || manifest_errors+=" $b:skill=$skill"
done < <(jq -r '.bundles | keys[]' "$MANIFEST")
[[ "$(jq -r '.addMcp.version' "$MANIFEST")" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || manifest_errors+=" add-mcp:version"
registry_values="$(jq -r '.groups.ai.commands.mcp.args[] | select(.name == "[bundle]") | .values | sort | join(" ")' "$ROOT/modules/ai-mcp/module.json")"
manifest_values="$(jq -r '.bundles | keys | sort | join(" ")' "$MANIFEST")"
[[ "$registry_values" == "$manifest_values" ]] || manifest_errors+=" module.json values ($registry_values) != bundles ($manifest_values)"
if [[ -z "$manifest_errors" ]]; then
    ok "1. modules/ai-mcp/data/mcp.json pins exact versions with sha512 integrity, each bundle skill is optional (bundled or external), and the registry lists every bundle"
else
    bad "1. modules/ai-mcp/data/mcp.json is invalid" "$manifest_errors"
fi

# 2. Empty HOME: list shows the bundle, check skips it (exit 0), unknown bundle and missing name fail
h2="$tmp/h2"; mkdir -p "$h2"
list_out="$(HOME="$h2" PATH="$stubs:$PATH" bash "$MCP" 2>&1)"
check_rc=0; check_out="$(HOME="$h2" PATH="$stubs:$PATH" bash "$MCP" -c 2>&1)" || check_rc=$?
unk_rc=0; HOME="$h2" bash "$MCP" -i nope >/dev/null 2>&1 || unk_rc=$?
noname_rc=0; HOME="$h2" bash "$MCP" -i >/dev/null 2>&1 || noname_rc=$?
if [[ "$list_out" == *"camoufox"*"$pin"* && "$check_rc" -eq 0 && "$check_out" == *"optional, not installed"* && "$unk_rc" -eq 1 && "$noname_rc" -eq 1 ]]; then
    ok "2. mcp.sh lists bundles, -c skips bundles that are not installed, and rejects unknown or missing bundle names"
else
    bad "2. mcp.sh list/check/argument handling failed" "list=$list_out check($check_rc)=$check_out unk=$unk_rc noname=$noname_rc"
fi

# 3. Missing helper: -i fails when node/npm/npx are absent (the feature must not silently do nothing)
nohelp="$tmp/nohelp"; mkdir -p "$nohelp"
for t in bash jq env cat sed awk grep sort paste mktemp dirname basename head tr cut du rm mkdir cp chmod ln readlink; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$nohelp/$t"
done
nh_rc=0; nh_out="$(HOME="$h2" PATH="$nohelp" bash "$MCP" -i -y camoufox 2>&1)" || nh_rc=$?
if [[ "$nh_rc" -ne 0 && "$nh_out" == *"is required"* ]]; then
    ok "3. mcp.sh -i fails with a clear message when node/npm/npx are missing"
else
    bad "3. mcp.sh -i did not fail without node/npm/npx" "rc=$nh_rc out=$nh_out"
fi

# 4. Non-interactive install without -y refuses the large download before any network call
y_rc=0; y_out="$(HOME="$h2" PATH="$stubs:$PATH" bash "$MCP" -i camoufox </dev/null 2>&1)" || y_rc=$?
if [[ "$y_rc" -ne 0 && "$y_out" == *"re-run with -y"* ]]; then
    ok "4. mcp.sh -i asks for -y before a large download when not run from a terminal"
else
    bad "4. mcp.sh -i download confirmation failed" "rc=$y_rc out=$y_out"
fi

# 5. Registered configs in all four formats: pinned is ok, an unpinned entry is drift
h5="$tmp/h5"; cache_rel="$(jq -r --arg os "$(platform_os)" '.bundles.camoufox.assets.cacheDir[$os]' "$MANIFEST")"
mkdir -p "$h5/.codex" "$h5/.copilot" "$h5/.gemini/config" "$h5/.agents/skills/camoufox-assistant" "$h5/$cache_rel"
write_configs() {
    local spec="$1"
    jq -n --arg p "$spec" '{numStartups: 3, mcpServers: {camoufox: {command: "npx", args: ["-y", $p]}, other: {command: "x", args: []}}}' >"$h5/.claude.json"
    jq -n --arg p "$spec" '{mcpServers: {camoufox: {type: "stdio", command: "npx", args: ["-y", $p], tools: ["*"]}, other: {command: "x"}}}' >"$h5/.copilot/mcp-config.json"
    jq -n --arg p "$spec" '{mcpServers: {camoufox: {command: "npx", args: ["-y", $p]}}}' >"$h5/.gemini/config/mcp_config.json"
    cat >"$h5/.codex/config.toml" <<EOF
model = "gpt-5"

[mcp_servers.camoufox]
command = "npx"
args = [ "-y", "$spec" ]

  [mcp_servers.camoufox.env]
  PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD = "1"

[mcp_servers.other]
command = "x"
EOF
}
write_configs "$pin"
printf -- '---\nname: camoufox-assistant\nmetadata:\n  version: "9.9.9"\n---\n' >"$h5/.agents/skills/camoufox-assistant/SKILL.md"
jq -n --arg v "$(jq -r '.bundles.camoufox.assets.browser' "$MANIFEST")" '($v | split("-")) as $p | {version: $p[0], release: $p[1]}' >"$h5/$cache_rel/version.json"
ok_list="$(HOME="$h5" PATH="$stubs:$PATH" bash "$MCP" -l 2>&1)"
ok_rc=0; ok_check="$(HOME="$h5" PATH="$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || ok_rc=$?
write_configs "camoufox-mcp-server@latest"
drift_list="$(HOME="$h5" PATH="$stubs:$PATH" bash "$MCP" -l 2>&1)"
drift_rc=0; drift_check="$(HOME="$h5" PATH="$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || drift_rc=$?
if [[ "$ok_list" =~ camoufox[[:space:]]+[^[:space:]]+[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok ]] && [[ "$ok_rc" -eq 0 ]] \
    && [[ "$drift_list" =~ drift[[:space:]]+drift[[:space:]]+drift[[:space:]]+drift ]] && [[ "$drift_rc" -ne 0 && "$drift_check" == *"drifted from the pin"* ]]; then
    ok "5. mcp.sh reads Claude, Codex (TOML), Copilot and Antigravity configs, accepts the pin, and flags an unpinned entry as drift"
else
    bad "5. mcp.sh pin detection failed" "ok=$ok_list check($ok_rc)=$ok_check drift=$drift_list check($drift_rc)=$drift_check"
fi

# 5b. Sync: an installed bundle that matches is left alone; a drifted pin triggers a re-apply
#     (run without npx here, so the re-apply stops at the helper check instead of the network)
write_configs "$pin"
sync_ok_rc=0; sync_ok="$(HOME="$h5" PATH="$stubs:$PATH" bash "$MCP" -s 2>&1)" || sync_ok_rc=$?
sync_none_rc=0; sync_none="$(HOME="$h2" PATH="$stubs:$PATH" bash "$MCP" -s 2>&1)" || sync_none_rc=$?
write_configs "camoufox-mcp-server@0.0.1"
for a in claude codex copilot agy; do ln -sf "$stubs/$a" "$nohelp/$a"; done
sync_drift_rc=0; sync_drift="$(HOME="$h5" PATH="$nohelp" bash "$MCP" -s 2>&1)" || sync_drift_rc=$?
if [[ "$sync_ok_rc" -eq 0 && "$sync_ok" == *"matches modules/ai-mcp/data/mcp.json"* && "$sync_none_rc" -eq 0 && "$sync_none" != *"camoufox"* \
    && "$sync_drift_rc" -ne 0 && "$sync_drift" == *"drifted from modules/ai-mcp/data/mcp.json; re-applying $pin"* ]]; then
    ok "5b. mcp.sh -s skips bundles that are not installed, leaves a matching one alone, and re-applies a drifted pin"
else
    bad "5b. mcp.sh -s failed" "ok($sync_ok_rc)=$sync_ok none($sync_none_rc)=$sync_none drift($sync_drift_rc)=$sync_drift"
fi

# 5c. Pin bumps need npm; without it -U fails clearly instead of reporting nothing
up_rc=0; up_out="$(HOME="$h2" PATH="$nohelp" bash "$MCP" -U -n 2>&1)" || up_rc=$?
if [[ "$up_rc" -ne 0 && "$up_out" == *"'npm' is required"* ]]; then
    ok "5c. mcp.sh -U fails with a clear message when npm is missing"
else
    bad "5c. mcp.sh -U without npm" "rc=$up_rc out=$up_out"
fi

# 5d. The update hook wires the report-only bump and the sync, never a bump that edits modules/ai-mcp/data/mcp.json
upd_bad=""
upd_part="$ROOT/modules/ai-mcp/hooks/update.sh"
upd="$(cat "$upd_part")"
if [[ "$upd" != *'mcp.sh" --update-pins --dry-run'* || "$upd" != *'mcp.sh" --sync'* ]] || grep -qE 'mcp\.sh" --update-pins"?$' "$upd_part"; then
    upd_bad="${upd_part##*/}"
fi
if [[ -z "$upd_bad" ]]; then
    ok "5d. the update hook runs rigz ai mcp -U -n (report only) and -s"
else
    bad "5d. the MCP wiring of the update hook is missing or bumps without review" "$upd_bad"
fi

# 6. Uninstall with failing agent CLIs falls back to editing the files, keeps other servers and settings
write_configs "$pin"
un_rc=0; un_out="$(HOME="$h5" PATH="$stubs:$PATH" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$MCP" -u camoufox 2>&1)" || un_rc=$?
left="$(jq -r '.mcpServers | keys | join(",")' "$h5/.claude.json")/$(jq -r '.numStartups' "$h5/.claude.json")/$(jq -r '.mcpServers | keys | join(",")' "$h5/.copilot/mcp-config.json")/$(jq -r '.mcpServers | keys | join(",")' "$h5/.gemini/config/mcp_config.json")"
toml="$(cat "$h5/.codex/config.toml")"
if [[ "$un_rc" -eq 0 && "$left" == "other/3/other/" && "$toml" == *'model = "gpt-5"'* && "$toml" == *"[mcp_servers.other]"* && "$toml" != *"camoufox"* \
    && ! -e "$h5/.agents/skills/camoufox-assistant" && -d "$h5/$cache_rel" && "$un_out" == *"add -P to delete it"* ]]; then
    ok "6. mcp.sh -u removes the server from all four configs (file fallback), keeps other servers and settings, removes the skill, keeps assets"
else
    bad "6. mcp.sh -u failed" "rc=$un_rc left=$left toml=$toml out=$un_out"
fi

# 7. -u -P also deletes the asset cache
write_configs "$pin"
HOME="$h5" PATH="$stubs:$PATH" RIGZ_SETUP_SKIP_INSTALLS=1 bash "$MCP" -u -P camoufox >/dev/null 2>&1 || true
if [[ ! -e "$h5/$cache_rel" ]]; then
    ok "7. mcp.sh -u -P deletes the downloaded assets"
else
    bad "7. mcp.sh -u -P kept ~/$cache_rel"
fi

# 8. The bundle's skill is external and optional: a default install leaves it alone, a named install
#    fetches it with the skills CLI and no telemetry, and then the default install keeps it up to date.
#    A fake npx stands in for the network and records its arguments and the telemetry switch.
#    Asked what a repository has (--list), it names one skill, as the skills CLI prints it: the
#    skill of the bundle is hidden from that list by its author, so only its own entry installs it.
h8="$tmp/h8"; b8="$tmp/b8"; mkdir -p "$h8" "$b8"
cat >"$b8/npx" <<'FAKE'
#!/usr/bin/env bash
printf '%s telemetry=%s\n' "$*" "${DISABLE_TELEMETRY:-on}" >>"$HOME/npx.log"
if [[ " $* " == *" --list "* ]]; then
    printf '◇  Available Skills\n│\n│    of-%s\n│\n│      Use when it is needed\n' "${4##*/}"
    exit 0
fi
name=""; prev=""
for a in "$@"; do [[ "$prev" == --skill ]] && name="$a"; prev="$a"; done
mkdir -p "$HOME/.agents/skills/$name"
printf -- '---\nname: %s\nmetadata:\n  version: "9.9.9"\n---\n' "$name" >"$HOME/.agents/skills/$name/SKILL.md"
FAKE
chmod +x "$b8/npx"
def_out="$(HOME="$h8" PATH="$b8:$PATH" bash "$SKILLS" -i 2>&1)"
def_has=0; [[ -e "$h8/.agents/skills/camoufox-assistant" ]] && def_has=1
def_log="$(cat "$h8/npx.log" 2>/dev/null)"
list_before="$(HOME="$h8" bash "$SKILLS" -l 2>&1)"
: >"$h8/npx.log"
HOME="$h8" PATH="$b8:$PATH" bash "$SKILLS" -i -s camoufox-assistant >/dev/null 2>&1
named_has=0; [[ -f "$h8/.agents/skills/camoufox-assistant/SKILL.md" ]] && named_has=1
named_log="$(cat "$h8/npx.log")"
echo stale >"$h8/.agents/skills/camoufox-assistant/SKILL.md"
HOME="$h8" PATH="$b8:$PATH" bash "$SKILLS" -i >/dev/null 2>&1
refreshed=0; grep -q 'name: camoufox-assistant' "$h8/.agents/skills/camoufox-assistant/SKILL.md" && refreshed=1
check8="$(HOME="$h8" bash "$SKILLS" -c 2>&1)"
if [[ "$def_has" -eq 0 && "$def_out" == *"Installed 2 skill(s)"* && "$def_log" != *"camoufox-assistant"* && "$def_log" == *"add igorlino/agent-skills --list telemetry=on"*"add igorlino/agent-skills --skill of-agent-skills -g -y -a universal telemetry=on"* \
    && "$list_before" == *"camoufox-assistant"*"missing"* \
    && "$named_has" -eq 1 && "$named_log" == "-y skills add igorlino/agent-skills --skill camoufox-assistant -g -y -a universal telemetry=1" \
    && "$refreshed" -eq 1 && "$check8" == *"camoufox-assistant"*"(external, from igorlino/agent-skills"* && ! -e "$ROOT/skills/camoufox" ]]; then
    ok "8. the optional external skill installs only by name, with telemetry off, is listed before that, and then stays updated by the default install"
else
    bad "8. optional external skill handling failed" "default_has=$def_has named=$named_has refreshed=$refreshed named_log=$named_log def_log=$def_log out=$def_out"
fi

# 9. Container mode, read back from all four config formats: the runner in the args and the pinned
#    image in the environment are "ok"; another image, or a missing image, is drift.
h9="$tmp/h9"; b9="$tmp/b9"
mkdir -p "$h9/.codex" "$h9/.copilot" "$h9/.gemini/config" "$h9/.agents/skills/camoufox-assistant/scripts" "$b9"
printf '#!/bin/sh\ncase "$1 $2" in "image inspect") exit "${FAKE_IMG:-0}" ;; esac\nexit 0\n' >"$b9/docker"; chmod +x "$b9/docker"
runner9="$h9/.agents/skills/camoufox-assistant/scripts/camoufox-sandbox.sh"
printf '#!/bin/sh\nexit 0\n' >"$runner9"
printf -- '---\nname: camoufox-assistant\nmetadata:\n  version: "9.9.9"\n---\n' >"$h9/.agents/skills/camoufox-assistant/SKILL.md"
image9="$(jq -r '.bundles.camoufox.container.image' "$MANIFEST")"
platform9="$(jq -r '.bundles.camoufox.container.platform // empty' "$MANIFEST")"
write_container_configs() {
    local img="$1" sv="${2:-9.9.9}" pf="${3-$platform9}"
    jq -n --arg r "$runner9" --arg i "$img" --arg v "$sv" --arg p "$pf" '{mcpServers: {camoufox: {command: "bash", args: [$r, "run"], env: ({CAMOUFOX_SANDBOX_IMAGE: $i, RIGZ_MCP_SKILL_VERSION: $v} + (if $p == "" then {} else {CAMOUFOX_SANDBOX_PLATFORM: $p} end))}}}' >"$h9/.claude.json"
    jq -n --arg r "$runner9" --arg i "$img" --arg v "$sv" --arg p "$pf" '{mcpServers: {camoufox: {type: "stdio", command: "bash", args: [$r, "run"], tools: ["*"], env: ({CAMOUFOX_SANDBOX_IMAGE: $i, RIGZ_MCP_SKILL_VERSION: $v} + (if $p == "" then {} else {CAMOUFOX_SANDBOX_PLATFORM: $p} end))}}}' >"$h9/.copilot/mcp-config.json"
    jq -n --arg r "$runner9" --arg i "$img" --arg v "$sv" --arg p "$pf" '{mcpServers: {camoufox: {command: "bash", args: [$r, "run"], env: ({CAMOUFOX_SANDBOX_IMAGE: $i, RIGZ_MCP_SKILL_VERSION: $v} + (if $p == "" then {} else {CAMOUFOX_SANDBOX_PLATFORM: $p} end))}}}' >"$h9/.gemini/config/mcp_config.json"
    # The array is wrapped over several lines, as the writer does for a long path.
    cat >"$h9/.codex/config.toml" <<TOML
model = "gpt-5"

[mcp_servers.camoufox]
command = "bash"
args = [
  "$runner9",
  "run"
]

  [mcp_servers.camoufox.env]
  CAMOUFOX_SANDBOX_IMAGE = "$img"
  RIGZ_MCP_SKILL_VERSION = "$sv"
TOML
    [[ -z "$pf" ]] || printf '  CAMOUFOX_SANDBOX_PLATFORM = "%s"\n' "$pf" >>"$h9/.codex/config.toml"
}
write_container_configs "$image9"
c_ok_rc=0; c_ok="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || c_ok_rc=$?
c_list="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -l 2>&1)"
c_sync="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -s camoufox 2>&1)"
c_noimg_rc=0; c_noimg="$(HOME="$h9" FAKE_IMG=1 PATH="$b9:$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || c_noimg_rc=$?
write_container_configs "example/other@sha256:0000"
c_drift_rc=0; c_drift="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || c_drift_rc=$?
c_drift_list="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -l 2>&1)"
write_container_configs "$image9" "0.0.1"
c_skill_rc=0; c_skill="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || c_skill_rc=$?
# A registration from before the platform was recorded names none.
write_container_configs "$image9" "9.9.9" ""
c_plat_rc=0; c_plat="$(HOME="$h9" PATH="$b9:$stubs:$PATH" bash "$MCP" -c camoufox 2>&1)" || c_plat_rc=$?
if [[ "$c_ok_rc" -eq 0 && "$(grep -c 'runs in the container, image pinned by digest' <<<"$c_ok")" -eq 4 && "$c_ok" == *"is on this machine"* \
    && "$c_ok" != *"Browser"* && "$c_list" =~ camoufox[[:space:]]+[^[:space:]]+[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+ok[[:space:]]+container \
    && "$c_sync" == *"matches modules/ai-mcp/data/mcp.json"* \
    && "$c_noimg_rc" -ne 0 && "$c_noimg" == *"pinned image is not on this machine"* \
    && "$c_drift_rc" -ne 0 && "$(grep -c 'names another image than modules/ai-mcp/data/mcp.json' <<<"$c_drift")" -eq 4 && "$c_drift_list" == *"drift"*"container"* \
    && "$c_skill_rc" -ne 0 && "$(grep -c 'the skill is now 9.9.9, and the images were prepared with 0.0.1' <<<"$c_skill")" -eq 4 \
    && "$c_plat_rc" -ne 0 && "$(grep -c "names no platform, and modules/ai-mcp/data/mcp.json names $platform9" <<<"$c_plat")" -eq 4 ]]; then
    ok "9. container mode is read from all four configs (a wrapped Codex array included); another image, a missing image, a skill newer than its images, and a registration without the platform are reported"
else
    bad "9. container mode check failed" "ok=$c_ok($c_ok_rc) list=$c_list noimg=$c_noimg drift=$c_drift skill=$c_skill plat=$c_plat"
fi

# 10. -m: an unknown mode, a bundle with no container section, and a Docker that does not answer all stop
#     before anything is registered.
m_bad_rc=0; m_bad="$(HOME="$h9" PATH="$stubs:$PATH" bash "$MCP" -i -m sideways camoufox 2>&1)" || m_bad_rc=$?
jq 'del(.bundles.camoufox.container)' "$MANIFEST" >"$tmp/no-container.json"
m_none_rc=0; m_none="$(HOME="$tmp/h10" RIGZ_MCP_MANIFEST="$tmp/no-container.json" PATH="$stubs:$PATH" bash "$MCP" -i -y -m container camoufox 2>&1)" || m_none_rc=$?
printf '#!/bin/sh\nexit 1\n' >"$tmp/dead-docker"; mkdir -p "$tmp/b10"; cp "$tmp/dead-docker" "$tmp/b10/docker"; chmod +x "$tmp/b10/docker"
m_dead_rc=0; m_dead="$(HOME="$tmp/h10" PATH="$tmp/b10:$stubs:$PATH" bash "$MCP" -i -y -m container camoufox 2>&1)" || m_dead_rc=$?
if [[ "$m_bad_rc" -ne 0 && "$m_bad" == *"Unknown mode: sideways"* \
    && "$m_none_rc" -ne 0 && "$m_none" == *"has no container mode"* \
    && "$m_dead_rc" -ne 0 && "$m_dead" == *"Docker is not reachable"* && ! -e "$tmp/h10/.claude.json" ]]; then
    ok "10. -m rejects an unknown mode, a bundle without a container section, and a Docker that does not answer, before it registers anything"
else
    bad "10. -m validation failed" "bad=$m_bad none=$m_none dead=$m_dead"
fi

# 11. -U keeps the container image pin in step with the bundle's version: it pins the digest of the
#     tag for a newer version, only reports it on a dry run, and leaves a pin alone when the tag of
#     the same version gives another digest. npm and docker are stand-ins; nothing is pulled.
b11="$tmp/b11"; mkdir -p "$b11"
cat >"$b11/npm" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
    "view add-mcp version") echo "$FAKE_ADD_VER" ;;
    "view "*" version") echo "$FAKE_PKG_VER" ;;
esac
exit 0
FAKE
cat >"$b11/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_DOCKER_LOG"
if [ "$1 $2 $3" = "buildx imagetools inspect" ]; then
    [ -n "${FAKE_DIGEST:-}" ] || { echo "ERROR: not found" >&2; exit 1; }
    printf '{"digest":"%s","manifests":[%s]}\n' "$FAKE_DIGEST" "${FAKE_PLATFORMS:-}"
fi
exit 0
FAKE
chmod +x "$b11"/*
add_ver="$(jq -r '.addMcp.version' "$MANIFEST")"; pkg_ver="$(jq -r '.bundles.camoufox.version' "$MANIFEST")"
repo11="$(jq -r '.bundles.camoufox.container.image | split("@")[0]' "$MANIFEST")"
pin11="$(jq -r '.bundles.camoufox.container.image | split("@")[1]' "$MANIFEST")"
new11="sha256:1111111111111111111111111111111111111111111111111111111111111111"
bump() { FAKE_ADD_VER="$add_ver" FAKE_PKG_VER="$pkg_ver" FAKE_DOCKER_LOG="$tmp/docker11.log" PATH="$b11:$stubs:$PATH" RIGZ_MCP_MANIFEST="$1" bash "$MCP" "${@:2}" 2>&1; }
cp "$MANIFEST" "$tmp/m-same.json"
u_same_rc=0; u_same="$(FAKE_DIGEST="$pin11" bump "$tmp/m-same.json" -U camoufox)" || u_same_rc=$?
jq '.bundles.camoufox.container.version = "0.0.1"' "$MANIFEST" >"$tmp/m-behind.json"
u_dry="$(FAKE_DIGEST="$new11" bump "$tmp/m-behind.json" -U -n camoufox)"
u_dry_kept="$(jq -r '.bundles.camoufox.container.version' "$tmp/m-behind.json")"
u_bump_rc=0; u_bump="$(FAKE_DIGEST="$new11" bump "$tmp/m-behind.json" -U camoufox)" || u_bump_rc=$?
u_bump_img="$(jq -r '.bundles.camoufox.container | "\(.image) \(.version)"' "$tmp/m-behind.json")"
cp "$MANIFEST" "$tmp/m-moved.json"
u_moved_rc=0; u_moved="$(FAKE_DIGEST="$new11" bump "$tmp/m-moved.json" -U camoufox)" || u_moved_rc=$?
u_moved_img="$(jq -r '.bundles.camoufox.container.image' "$tmp/m-moved.json")"
jq '.bundles.camoufox.container.version = "0.0.1"' "$MANIFEST" >"$tmp/m-notag.json"
u_notag_rc=0; u_notag="$(FAKE_DIGEST="" bump "$tmp/m-notag.json" -U camoufox)" || u_notag_rc=$?
u_notag_img="$(jq -r '.bundles.camoufox.container | "\(.image) \(.version)"' "$tmp/m-notag.json")"
# A new release with no build for the named platform is refused; one with more builds is pinned, with a note.
pf() { printf '{"platform":{"os":"%s","architecture":"%s"}}' "${1%/*}" "${1#*/}"; }
jq '.bundles.camoufox.container.version = "0.0.1"' "$MANIFEST" >"$tmp/m-noplat.json"
u_noplat_rc=0; u_noplat="$(FAKE_DIGEST="$new11" FAKE_PLATFORMS="$(pf linux/arm64),$(pf unknown/unknown)" bump "$tmp/m-noplat.json" -U camoufox)" || u_noplat_rc=$?
u_noplat_img="$(jq -r '.bundles.camoufox.container | "\(.image) \(.version)"' "$tmp/m-noplat.json")"
jq '.bundles.camoufox.container.version = "0.0.1"' "$MANIFEST" >"$tmp/m-multi.json"
u_multi_rc=0; u_multi="$(FAKE_DIGEST="$new11" FAKE_PLATFORMS="$(pf linux/amd64),$(pf linux/arm64),$(pf unknown/unknown)" bump "$tmp/m-multi.json" -U camoufox)" || u_multi_rc=$?
u_multi_img="$(jq -r '.bundles.camoufox.container | "\(.image) \(.platform)"' "$tmp/m-multi.json")"
if [[ "$u_noplat_rc" -ne 0 && "$u_noplat" == *"has no build for $platform9 (it has: linux/arm64)"*"Nothing was changed"* && "$u_noplat_img" == "$repo11@$pin11 0.0.1" \
    && "$u_multi_rc" -eq 0 && "$u_multi" == *"now has builds for: linux/amd64 linux/arm64"* && "$u_multi_img" == "$repo11@$new11 $platform9" \
    && "$u_same_rc" -eq 0 && "$u_same" == *"container image $repo11:$pkg_ver is the pinned digest"* \
    && "$u_dry" == *"container image for $pkg_ver is available"* && "$u_dry_kept" == "0.0.1" \
    && "$u_bump_rc" -eq 0 && "$u_bump" == *"- $pin11"*"+ $new11"* && "$u_bump_img" == "$repo11@$new11 $pkg_ver" \
    && "$u_moved_rc" -ne 0 && "$u_moved" == *"now gives another digest than the pin"*"Nothing was changed"* && "$u_moved_img" == "$repo11@$pin11" \
    && "$u_notag_rc" -eq 0 && "$u_notag" == *"no image $repo11:$pkg_ver yet"* && "$u_notag_img" == "$repo11@$pin11 0.0.1" ]] \
    && ! grep -qE '^(pull|run|build) ' "$tmp/docker11.log"; then
    ok "11. -U pins the image digest of the bundle's version, reports only on a dry run, refuses a tag that moved under the same version, keeps the pin when no image exists yet, refuses a release with no build for the named platform, and pulls nothing"
else
    bad "11. -U container image pin failed" "same=$u_same dry=$u_dry bump=$u_bump($u_bump_img) moved=$u_moved($u_moved_rc) notag=$u_notag($u_notag_img) noplat=$u_noplat($u_noplat_img) multi=$u_multi($u_multi_img)"
fi

# 11b. -U -n reports a newer npm release once per package: the package is named only when it
#      differs from the bundle ("add-mcp add-mcp" said it twice in the rigz update summary).
u_npm="$(FAKE_ADD_VER=99.0.0 FAKE_PKG_VER=99.0.0 FAKE_DIGEST="" FAKE_DOCKER_LOG="$tmp/docker11.log" PATH="$b11:$stubs:$PATH" \
    RIGZ_MCP_MANIFEST="$tmp/m-same.json" bash "$MCP" -U -n 2>&1)"
if [[ "$u_npm" == *"add-mcp      $add_ver -> 99.0.0 available (review and bump: rigz ai mcp -U)"* \
    && "$u_npm" == *"camoufox (camoufox-mcp-server) $(jq -r '.bundles.camoufox.version' "$MANIFEST") -> 99.0.0 available"* \
    && "$u_npm" != *"add-mcp add-mcp"* ]]; then
    ok "11b. -U -n names an npm package once, and only when it differs from the bundle"
else
    bad "11b. -U -n npm report" "$u_npm"
fi

# 12. The whole container install with stand-ins: a newer skill makes -s prepare the images again,
#     re-register with the new skill version, and remove the image and the firewall image it replaced.
#     docker, npm, npx and the skill's runner are stand-ins; the registration is written by a fake add-mcp.
h12="$tmp/h12"; b12="$tmp/b12"
mkdir -p "$h12/.codex" "$h12/.copilot" "$h12/.gemini/config" "$h12/.agents/skills/camoufox-assistant/scripts" "$b12"
ln -s "$h12/.agents/skills" "$h12/.claude-skills-unused"
for a in claude codex copilot agy; do ln -sf "$stubs/$a" "$b12/$a"; done
runner12="$h12/.agents/skills/camoufox-assistant/scripts/camoufox-sandbox.sh"
skill12="$h12/.agents/skills/camoufox-assistant/SKILL.md"
printf -- '---\nname: camoufox-assistant\nmetadata:\n  version: "2.0.0"\n---\n' >"$skill12"
# The runner: pull "builds" a new firewall image, check passes unless told otherwise.
cat >"$runner12" <<'FAKE'
#!/usr/bin/env bash
printf 'runner %s image=%s platform=%s\n' "$*" "${CAMOUFOX_SANDBOX_IMAGE:-}" "${CAMOUFOX_SANDBOX_PLATFORM:-}" >>"$FAKE_LOG"
case "$1" in
    pull) echo "fw-new" >"$FAKE_STATE/fw-id" ;;
    check) exit "${FAKE_CHECK_RC:-0}" ;;
esac
exit 0
FAKE
cat >"$b12/docker" <<'FAKE'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
case "$1 ${2:-}" in
    "images -q") cat "$FAKE_STATE/fw-id" ;;
    "image inspect") if [ "${FAKE_OLD_GONE:-0}" = 1 ] && [ "$3" = "fw-old" ]; then exit 1; fi ;;
    "rmi "*) [ "${FAKE_RMI_RC:-0}" = 0 ] || exit 1 ;;
esac
exit 0
FAKE
cat >"$b12/npm" <<'FAKE'
#!/usr/bin/env bash
case "$*" in "view "*" dist.integrity") echo "$FAKE_INTEGRITY" ;; esac
exit 0
FAKE
# npx: "skills add" leaves the installed skill alone; "add-mcp" writes the four registrations.
cat >"$b12/npx" <<'FAKE'
#!/usr/bin/env bash
case "$*" in *"skills add"*) exit 0 ;; esac
runner=""; img=""; sv=""; pf=""
for a in "$@"; do
    case "$a" in
        "bash "*" run") runner="${a#bash }"; runner="${runner% run}" ;;
        CAMOUFOX_SANDBOX_IMAGE=*) img="${a#*=}" ;;
        RIGZ_MCP_SKILL_VERSION=*) sv="${a#*=}" ;;
        CAMOUFOX_SANDBOX_PLATFORM=*) pf="${a#*=}" ;;
    esac
done
[ -n "$runner" ] || exit 0
entry="$(jq -n --arg r "$runner" --arg i "$img" --arg v "$sv" --arg p "$pf" '{command: "bash", args: [$r, "run"], env: {CAMOUFOX_SANDBOX_IMAGE: $i, RIGZ_MCP_SKILL_VERSION: $v, CAMOUFOX_SANDBOX_PLATFORM: $p}}')"
for f in "$HOME/.claude.json" "$HOME/.copilot/mcp-config.json" "$HOME/.gemini/config/mcp_config.json"; do
    jq -n --argjson e "$entry" '{mcpServers: {camoufox: $e}}' >"$f"
done
printf '[mcp_servers.camoufox]\ncommand = "bash"\nargs = [ "%s", "run" ]\n\n  [mcp_servers.camoufox.env]\n  CAMOUFOX_SANDBOX_IMAGE = "%s"\n  RIGZ_MCP_SKILL_VERSION = "%s"\n  CAMOUFOX_SANDBOX_PLATFORM = "%s"\n' "$runner" "$img" "$sv" "$pf" >"$HOME/.codex/config.toml"
FAKE
chmod +x "$b12"/* "$runner12"
st12="$tmp/st12"; mkdir -p "$st12"; echo "fw-old" >"$st12/fw-id"
repo12="$(jq -r '.bundles.camoufox.container.image | split("@")[0]' "$MANIFEST")"
old12="$repo12@sha256:2222222222222222222222222222222222222222222222222222222222222222"
# Before: registered with an older image and an older skill version.
entry12="$(jq -n --arg r "$runner12" --arg i "$old12" '{command: "bash", args: [$r, "run"], env: {CAMOUFOX_SANDBOX_IMAGE: $i, RIGZ_MCP_SKILL_VERSION: "1.0.0"}}')"
for f in "$h12/.claude.json" "$h12/.copilot/mcp-config.json" "$h12/.gemini/config/mcp_config.json"; do jq -n --argjson e "$entry12" '{mcpServers: {camoufox: $e}}' >"$f"; done
printf '[mcp_servers.camoufox]\ncommand = "bash"\nargs = [ "%s", "run" ]\n\n  [mcp_servers.camoufox.env]\n  CAMOUFOX_SANDBOX_IMAGE = "%s"\n  RIGZ_MCP_SKILL_VERSION = "1.0.0"\n' "$runner12" "$old12" >"$h12/.codex/config.toml"
run12() { HOME="$h12" FAKE_LOG="$tmp/log12" FAKE_STATE="$st12" FAKE_INTEGRITY="$(jq -r '.addMcp.integrity' "$MANIFEST")" RIGZ_SETUP_SKIP_INSTALLS=1 PATH="$b12:$stubs:$PATH" bash "$MCP" "$@" 2>&1; }
: >"$tmp/log12"
s12_rc=0; s12="$(run12 -s camoufox)" || s12_rc=$?
log12="$(cat "$tmp/log12")"
now12="$(jq -r '.mcpServers.camoufox.env | "\(.CAMOUFOX_SANDBOX_IMAGE) \(.RIGZ_MCP_SKILL_VERSION) \(.CAMOUFOX_SANDBOX_PLATFORM)"' "$h12/.claude.json")"
c12_rc=0; c12="$(run12 -c camoufox)" || c12_rc=$?
: >"$tmp/log12"
s12_again="$(run12 -s camoufox)"
log12_again="$(cat "$tmp/log12")"
# An image store that already dropped the old firewall image: nothing to remove, and no message about it.
printf -- '---\nname: camoufox-assistant\nmetadata:\n  version: "2.5.0"\n---\n' >"$skill12"
echo "fw-old" >"$st12/fw-id"; : >"$tmp/log12"
g12="$(FAKE_OLD_GONE=1 run12 -s camoufox)"
log12_gone="$(cat "$tmp/log12")"
# A failed sandbox check registers nothing and removes nothing.
printf -- '---\nname: camoufox-assistant\nmetadata:\n  version: "3.0.0"\n---\n' >"$skill12"
: >"$tmp/log12"
f12_rc=0; f12="$(FAKE_CHECK_RC=1 run12 -s camoufox)" || f12_rc=$?
log12_fail="$(cat "$tmp/log12")"
kept12="$(jq -r '.mcpServers.camoufox.env.RIGZ_MCP_SKILL_VERSION' "$h12/.claude.json")"
if [[ "$s12_rc" -eq 0 && "$s12" == *"drifted from modules/ai-mcp/data/mcp.json or from its skill"* \
    && "$log12" == *"runner pull image=$image9 platform=$platform9"*"runner check image=$image9 platform=$platform9"* \
    && "$now12" == "$image9 2.0.0 $platform9" && "$(grep -c 'registered to run in the container' <<<"$s12")" -eq 4 \
    && "$log12" == *"docker rmi $old12"* && "$log12" == *"docker rmi fw-old"* \
    && "$s12" == *"Removed the previous image"*"Removed the previous firewall image fw-old"* \
    && "$c12_rc" -eq 0 && "$s12_again" == *"matches modules/ai-mcp/data/mcp.json"* && "$log12_again" != *"runner pull"* && "$log12_again" != *"docker rmi"* \
    && "$g12" == *"registered to run in the container"* && "$g12" != *"previous firewall image"* && "$log12_gone" != *"docker rmi fw-old"* \
    && "$f12_rc" -ne 0 && "$f12" == *"sandbox check failed, so nothing was registered"* && "$kept12" == "2.5.0" && "$log12_fail" != *"docker rmi"* ]]; then
    ok "12. a newer skill makes -s prepare the images again, re-register, and remove the replaced image and firewall image; a second -s does nothing; a failed sandbox check registers and removes nothing"
else
    bad "12. container sync failed" "sync=$s12($s12_rc) now=$now12 check=$c12($c12_rc) again=$s12_again fail=$f12($f12_rc) kept=$kept12 log=$log12"
fi

echo
if [[ "$failed" -gt 0 ]]; then
    echo "❌ test-ai-mcp: $failed failed, $passed passed" >&2
    exit 1
fi
echo "✅ test-ai-mcp: $passed passed"
