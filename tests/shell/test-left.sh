#!/usr/bin/env bash
# shellcheck disable=SC2015  # "cond && ok || bad": ok always succeeds
# What leaves a list, through the real binary: rigz records the keys of each list, names what
# left it and is still installed, and removes it only after a question. A file of an overlay
# with a fault does not make its entries look as if they had left.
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
export HOME="$tmp/home" RIGZ_SETUP_SKIP_INSTALLS=1
mkdir -p "$HOME"
record="$XDG_STATE_HOME/rigz/lists/ai-skills/external-skills.json.left.json"
skills="$HOME/.agents/skills"

data="$tmp/one/modules/one-picks/data"
mkdir -p "$data" "$XDG_CONFIG_HOME/rigz"
jq -n '{id: "one-picks", uses: ["ai-skills"]}' > "$tmp/one/modules/one-picks/module.json"
with_skill() { jq -n '{entries: [{name: "left-demo", repo: "example/skills"}]}' > "$data/external-skills.json"; }
without_skill() { jq -n '{entries: []}' > "$data/external-skills.json"; }
jq -n --arg a "$tmp/one" '{schema: 1, overlays: [{name: "one", path: $a, origin: $a, dev: true, approved: {}}]}' \
    > "$XDG_CONFIG_HOME/rigz/overlays.json"
# installed <name> [repository]: a copy of a skill, and with a repository the entry that the
# skills CLI writes to its lock file for a skill that it installed from there.
lock="$HOME/.agents/.skill-lock.json"
installed() {
    mkdir -p "$skills/$1" && printf -- '---\nname: %s\ndescription: a test skill\n---\n' "$1" > "$skills/$1/SKILL.md"
    [[ -n "${2:-}" ]] || return 0
    [[ -f "$lock" ]] || echo '{"version": 3, "skills": {}}' > "$lock"
    jq --arg n "$1" --arg r "$2" '.skills[$n] = {source: $r, sourceType: "github"}' "$lock" > "$lock.new" && mv "$lock.new" "$lock"
}
left() { jq -r '.left | keys | join(" ")' "$record" 2>/dev/null || echo "no record"; }

# 1. The first run records the keys and finds nothing.
with_skill
installed left-demo Example/Skills
installed mine-alone
"$RIGZ" ai skills -h >/dev/null 2>&1 || true
if [[ "$(left)" == "" ]] && jq -e '.known | has("left-demo")' "$record" >/dev/null; then
    ok "1. the first run records the keys of the list and finds nothing that left"
else
    bad "1. first run" "left: $(left) | $(cat "$record" 2>&1 | head -c 300)"
fi

# 2. The entry leaves the file of the overlay: the check names the skill, as a note.
without_skill
out="$("$RIGZ" ai skills -c 2>&1)" || true
if [[ "$(left)" == "left-demo" && "$out" == *"left the list and are still installed: left-demo (remove: rigz ai skills -p)"* ]]; then
    ok "2. a skill that left the list is named by the check, with the command that removes it"
else
    bad "2. the note" "left: $(left) | $(grep -i 'left the list' <<<"$out" || true)"
fi

# 3. Without a terminal and without -y nothing is removed, and the exit code is 3.
out="$("$RIGZ" ai skills -p </dev/null 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 3 && -f "$skills/left-demo/SKILL.md" && "$out" == *"needs your answer"* ]]; then
    ok "3. without a terminal the question is not answered for the person: exit 3, nothing removed"
else
    bad "3. no terminal" "rc=$rc $out"
fi

# 4. A file of the overlay with a fault: its entries are missing, and they have not left.
with_skill
"$RIGZ" ai skills -h >/dev/null 2>&1 || true
back="$(left)"
installed two-demo example/skills
installed same-name someone/else
installed no-origin
jq -n '{entries: [{name: "left-demo", repo: "example/skills"}, {name: "two-demo", repo: "example/skills"},
    {name: "same-name", repo: "example/skills"}, {name: "no-origin", repo: "example/skills"}]}' > "$data/external-skills.json"
"$RIGZ" ai skills -h >/dev/null 2>&1 || true
printf '{not json' > "$data/external-skills.json"
"$RIGZ" ai skills -h >/dev/null 2>&1 || true
out="$("$RIGZ" ai skills -p -y 2>&1)" || true
if [[ "$back" == "" && "$(left)" == "" && -f "$skills/two-demo/SKILL.md" && "$out" == *"Nothing to remove"* ]]; then
    ok "4. a key that comes back leaves the record, and a file with a fault makes nothing leave"
else
    bad "4. a fault" "back: $back | left: $(left) | $out"
fi

# 5. With -y the skills that left go, and a skill that was never in the list stays.
without_skill
out="$("$RIGZ" ai skills -p -y 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && ! -e "$skills/left-demo" && ! -e "$skills/two-demo" && -f "$skills/mine-alone/SKILL.md" && "$out" == *"Removed left-demo"* \
    && -f "$skills/same-name/SKILL.md" && -f "$skills/no-origin/SKILL.md" && "$out" == *"Left alone"*"same-name"* && "$out" == *"Left alone"*"no-origin"* ]]; then
    ok "5. -p -y removes what came from the list, and leaves a skill of the same name from elsewhere, one of unknown origin, and one never in it"
else
    bad "5. prune" "rc=$rc $out | $(ls "$skills")"
fi

# 6. What is removed is not named again.
out="$("$RIGZ" ai skills -c 2>&1)" || true
[[ "$out" != *"left the list"* ]] && ok "6. after the removal the check has no note" || bad "6. note stays" "$(grep 'left the list' <<<"$out")"

# VS Code. The code CLI is a stub that keeps the installed extensions in a file.
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
vs="vscode-extensions.$(platform_os).json"
vs_record="$XDG_STATE_HOME/rigz/lists/tool-vscode/$vs.left.json"
jq -n '{id: "one-picks", uses: ["ai-skills", "tool-vscode"]}' > "$tmp/one/modules/one-picks/module.json"
jq -n '{entries: [{key: "left-ext", id: "Demo.Left-Ext", category: "lang", description: "An extension of the overlay"}]}' > "$data/$vs"
have="$tmp/code-installed"
printf 'demo.left-ext\nhand.installed\n' > "$have"
cat > "$tmp/code" <<STUB
#!/usr/bin/env bash
case "\${1:-}" in
    --list-extensions) cat "$have" ;;
    --uninstall-extension) grep -vixF "\$2" "$have" > "$have.new" || true; mv "$have.new" "$have" ;;
esac
STUB
chmod +x "$tmp/code"
vsc() { VSCODE_BIN="$tmp/code" VSCODE_SETTINGS_PATH="$tmp/vs-settings.json" VSCODE_EXTRA_JSON_PATH="$tmp/vs-extra.json" "$RIGZ" tool vscode "$@"; }

# 7. An extension that leaves the list is uncurated, and the check says which of the uncurated left.
vsc -l >/dev/null 2>&1 || true
jq -n '{entries: []}' > "$data/$vs"
out="$(vsc -c 2>&1)" || true
if [[ "$(jq -r '.left | keys | join(" ")' "$vs_record" 2>/dev/null)" == "left-ext" \
    && "$out" == *"Of these, 1 left the list: Demo.Left-Ext — remove only these: rigz tool vscode -x left"* ]]; then
    ok "7. the check of VS Code names the uncurated extension that left the list"
else
    bad "7. VS Code note" "$(cat "$vs_record" 2>&1 | head -c 200) | $(grep -i 'uncurated\|left' <<<"$out" || true)"
fi

# 8. Without a terminal and without -y nothing is uninstalled.
out="$(vsc -x left </dev/null 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 3 ]] && grep -qx 'demo.left-ext' "$have"; then
    ok "8. -x left without a terminal: exit 3, nothing uninstalled"
else
    bad "8. VS Code no terminal" "rc=$rc $out"
fi

# 9. -x left -y uninstalls what left the list, and not the extension that a person installed.
out="$(vsc -x left -y 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 ]] && ! grep -qx 'demo.left-ext' "$have" && grep -qx 'hand.installed' "$have"; then
    ok "9. -x left -y uninstalls the extension that left, and leaves one installed by hand"
else
    bad "9. VS Code prune" "rc=$rc $out | $(paste -sd' ' - < "$have")"
fi

# 10. -y alone is still refused.
out="$(vsc -y 2>&1)" && rc=0 || rc=$?
[[ "$rc" -ne 0 && "$out" == *"only apply together with -t"* ]] && ok "10. -y without -t and without -x left is refused" || bad "10. -y alone" "rc=$rc $out"

# Chrome. rigz does not remove an extension of Chrome: it names it and the page that removes it.
ch_id="abcdefghijklmnopabcdefghijklmnop"
ch_other="ponmlkjihgfedcbaponmlkjihgfedcba"
export CHROME_DATA_DIR="$tmp/chrome-data"
for id in "$ch_id" "$ch_other"; do
    mkdir -p "$CHROME_DATA_DIR/Default/Extensions/$id/1.0_0"
    printf '{"name": "x", "version": "1.0", "manifest_version": 3}\n' > "$CHROME_DATA_DIR/Default/Extensions/$id/1.0_0/manifest.json"
done
jq -n '{id: "one-picks", uses: ["ai-skills", "tool-vscode", "tool-chrome"]}' > "$tmp/one/modules/one-picks/module.json"
jq -n --arg id "$ch_id" '{entries: [{key: "left-chrome", id: $id, category: "dev", recommended: false, description: "An extension of the overlay"}]}' \
    > "$data/chrome-extensions.json"
"$RIGZ" tool chrome -l >/dev/null 2>&1 || true
jq -n '{entries: []}' > "$data/chrome-extensions.json"

# 11. -L names the extension that left, its profile and the page of Chrome, and deletes nothing.
out="$("$RIGZ" tool chrome -L 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"left-chrome"*"profile: Default"*"chrome://extensions/?id=$ch_id"* && "$out" != *"$ch_other"* \
    && -f "$CHROME_DATA_DIR/Default/Extensions/$ch_id/1.0_0/manifest.json" ]]; then
    ok "11. Chrome: -L names what left, with the page that removes it, and deletes nothing"
else
    bad "11. Chrome -L" "rc=$rc $out"
fi

# 12. The same as JSON, for an agent.
out="$("$RIGZ" tool chrome -L -j 2>/dev/null)" || true
if [[ "$(jq -r '.left | length' <<<"$out" 2>/dev/null)" == 1 && "$(jq -r '.left[0] | .key + " " + .id + " " + .profile + " " + .remove' <<<"$out")" == "left-chrome $ch_id Default chrome://extensions/?id=$ch_id" ]]; then
    ok "12. Chrome: -L -j gives the key, the id, the profile and the page"
else
    bad "12. Chrome JSON" "$out"
fi

# 13. The check has a note, not a fault, and nothing once the extension is gone from the profile.
out="$("$RIGZ" tool chrome -c 2>&1)" || true
rm -rf "$CHROME_DATA_DIR/Default/Extensions/$ch_id"
after="$("$RIGZ" tool chrome -L 2>&1)" || true
if [[ "$out" == *"Left the list, still installed"*"left-chrome (see: rigz tool chrome -L)"* && "$after" == *"Nothing to remove"* ]]; then
    ok "13. Chrome: the check names it as a note, and no more once Chrome removed it"
else
    bad "13. Chrome check" "$(grep -i 'left' <<<"$out" || true) | $after"
fi

# MCP bundles. The agent CLIs are stubs that fail, so the removal goes through the config file.
stubs="$tmp/stubs"
mkdir -p "$stubs"
for a in claude codex agy copilot; do printf '#!/bin/sh\nexit 1\n' > "$stubs/$a"; chmod +x "$stubs/$a"; done
mcp() { PATH="$stubs:$PATH" "$RIGZ" ai mcp "$@"; }
jq -n '{id: "one-picks", uses: ["ai-skills", "tool-vscode", "tool-chrome", "ai-mcp"]}' > "$tmp/one/modules/one-picks/module.json"
bundle() { jq -n --arg s "$1" --arg p "$2" '{description: "A bundle of the overlay", server: $s, package: $p, version: "1.0.0",
    integrity: "sha512-x", skill: "left-bundle-skill"}'; }
jq -n --argjson a "$(bundle left-srv left-mcp-server)" --argjson b "$(bundle mine-srv mine-mcp-server)" \
    '{entries: {"left-bundle": $a, "mine-bundle": $b}}' > "$data/mcp.json"
# left-srv runs the package of the bundle; mine-srv is a server that the person registered
# under the same name with another package.
jq -n '{mcpServers: {"left-srv": {command: "npx", args: ["-y", "left-mcp-server@1.0.0"]},
    "mine-srv": {command: "npx", args: ["-y", "my-own-server@2.0.0"]}, "untouched": {command: "x", args: ["y"]}}}' > "$HOME/.claude.json"
mcp -l >/dev/null 2>&1 || true
jq -n '{entries: {}}' > "$data/mcp.json"

# 14. The list has a note for the bundle that left, and not for the server of the person.
out="$(mcp -l 2>&1)" || true
if [[ "$out" == *"Left the list and still installed: left-bundle (remove: rigz ai mcp -p)"* ]]; then
    ok "14. MCP: the list names the bundle that left, and not a server that runs another package"
else
    bad "14. MCP note" "$(grep -i 'left' <<<"$out" || true) | $(cat "$XDG_STATE_HOME/rigz/lists/ai-mcp/mcp.json.left.json" 2>&1 | head -c 300)"
fi

# 15. Without a terminal and without -y nothing is removed.
out="$(mcp -p </dev/null 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 3 && "$(jq -r '.mcpServers | keys | join(" ")' "$HOME/.claude.json")" == "left-srv mine-srv untouched" ]]; then
    ok "15. MCP: -p without a terminal: exit 3, no config changed"
else
    bad "15. MCP no terminal" "rc=$rc $out"
fi

# 16. -p -y removes the server of the bundle from the config, and nothing else.
out="$(mcp -p -y 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$(jq -r '.mcpServers | keys | join(" ")' "$HOME/.claude.json")" == "mine-srv untouched" ]]; then
    ok "16. MCP: -p -y removes the server of the bundle that left, and leaves the other servers"
else
    bad "16. MCP prune" "rc=$rc $out | $(jq -c '.mcpServers | keys' "$HOME/.claude.json")"
fi

# The Brewfile. brew is a stub that keeps what is installed in files.
bf="Brewfile.$(platform_os)"
brewdir="$tmp/brew"
mkdir -p "$brewdir"
printf '%s\n' left-formula dep-formula needed-formula tap-formula unrelated > "$brewdir/formulae"
printf '%s\n' left-formula needed-formula tap-formula unrelated > "$brewdir/requested"
printf '%s\n' left-cask > "$brewdir/casks"
: > "$brewdir/log"
cat > "$stubs/brew" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$brewdir/log"
case "\$1 \${2:-}" in
    "list --formula") cat "$brewdir/formulae" ;;
    "list --cask") cat "$brewdir/casks" ;;
    "list --installed-on-request") cat "$brewdir/requested" ;;
    "uses --installed") [[ "\$3" == needed-formula ]] && echo other-formula ;;
    "uninstall --formula") grep -vxF "\$3" "$brewdir/formulae" > "$brewdir/new"; mv "$brewdir/new" "$brewdir/formulae" ;;
esac
exit 0
STUB
chmod +x "$stubs/brew"
bundle() { PATH="$stubs:$PATH" "$RIGZ" apps bundle "$@"; }
jq -n '{id: "one-picks", uses: ["ai-skills", "tool-vscode", "tool-chrome", "ai-mcp", "apps"]}' > "$tmp/one/modules/one-picks/module.json"
printf 'brew "%s"\n' left-formula dep-formula needed-formula gone-formula some/tap/tap-formula > "$data/$bf"
printf 'cask "left-cask"\n' >> "$data/$bf"
bundle -p >/dev/null 2>&1 || true
printf '# nothing any more\n' > "$data/$bf"

# 17. -l sorts what left: formulae that may go, formulae that stay and why, and casks.
out="$(bundle -l 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"left-formula "*"formula (remove: rigz apps bundle -x)"* && "$out" == *"tap-formula "*"(remove:"* \
    && "$out" == *"dep-formula "*"stays: it came as a dependency"* && "$out" == *"needed-formula "*"stays: needed by other-formula"* \
    && "$out" == *"left-cask "*"rigz does not uninstall it here"* && "$out" != *gone-formula* && "$out" != *unrelated* ]]; then
    ok "17. Brewfile: -l names what may go, what stays and why, and the casks; nothing that was never in it"
else
    bad "17. Brewfile -l" "rc=$rc $out"
fi

# 18. Without a terminal nothing is uninstalled, and a dry run uninstalls nothing either.
out="$(bundle -x </dev/null 2>&1)" && rc=0 || rc=$?
dry="$(bundle -x -y -n 2>&1)" || true
if [[ "$rc" -eq 3 && "$dry" == *"left-formula"* ]] && ! grep -q '^uninstall' "$brewdir/log"; then
    ok "18. Brewfile: -x without a terminal ends with 3, and -n lists only; brew uninstall never ran"
else
    bad "18. Brewfile no terminal" "rc=$rc $out | $(grep '^uninstall' "$brewdir/log" || true)"
fi

# 19. -x -y uninstalls the two formulae by name, and nothing else.
out="$(bundle -x -y 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$(grep '^uninstall' "$brewdir/log" | paste -sd'|' -)" == "uninstall --formula left-formula|uninstall --formula tap-formula" \
    && "$(paste -sd' ' - < "$brewdir/formulae")" == "dep-formula needed-formula unrelated" ]]; then
    ok "19. Brewfile: -x -y uninstalls only the formulae that left and that nothing needs"
else
    bad "19. Brewfile prune" "rc=$rc $out | $(grep '^uninstall' "$brewdir/log" | paste -sd'|' -)"
fi

printf "left tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
