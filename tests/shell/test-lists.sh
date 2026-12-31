#!/usr/bin/env bash
# shellcheck disable=SC2015  # "cond && ok || bad": ok always succeeds
# The data lists of rigz with two overlays, through the real binary: a module of an overlay that
# names the owner of a list in "uses" and has a file of the same name in its data folder adds
# entries, leaves entries out, and puts its own in the place of one. The scripts of the owner
# then read the changed list. An overlay never changes what another overlay brought.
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
system="$(platform_os)"
export HOME="$tmp/home"
mkdir -p "$HOME"
lists="$XDG_STATE_HOME/rigz/lists"

# Two overlays, one module each, with a file for every list.
one="$tmp/one/modules/one-picks/data" two="$tmp/two/modules/two-picks/data"
mkdir -p "$one" "$two"
manifest() { jq -n --arg id "$1" '{id: $id, uses: ["tool-vscode", "tool-chrome", "ai-mcp", "ai-skills", "apps"]}'; }
manifest one-picks > "$tmp/one/modules/one-picks/module.json"
manifest two-picks > "$tmp/two/modules/two-picks/module.json"
vs="vscode-extensions.$system.json"
first_vs="$(jq -r '.[0].key' "$ROOT/modules/tool-vscode/data/$vs")"
second_vs="$(jq -r '.[1].key' "$ROOT/modules/tool-vscode/data/$vs")"
first_chrome="$(jq -r '.[0].key' "$ROOT/modules/tool-chrome/data/chrome-extensions.json")"
# The key of an entry of the skills is its name, or without one its repository: the entry then
# stands for the whole repository. This one is a repository that no other entry names.
first_skill="$(jq -r '([.skills[] | select(.name | not) | .repo] - [.skills[] | select(.name) | .repo])[0]' "$ROOT/modules/ai-skills/data/external-skills.json")"
first_bundle="$(jq -r '.bundles | keys[0]' "$ROOT/modules/ai-mcp/data/mcp.json")"

jq -n --arg skip "$first_vs" --arg over "$second_vs" '{skip: [$skip], entries: [
    {key: $over, id: "mine.changed", category: "ai", description: "The entry of rigz, changed"},
    {key: "one-ext", id: "one.ext", category: "lang", description: "An extension of the first overlay"}]}' > "$one/$vs"
jq -n --arg over "$second_vs" '{skip: [$over], entries: [
    {key: "one-ext", id: "two.wants-it-too", category: "lang", description: "The same key again"},
    {key: "two-ext", id: "two.ext", category: "lang", description: "An extension of the second overlay"}]}' > "$two/$vs"
jq -n --arg skip "$first_chrome" '{skip: [$skip], entries: [{key: "one-chrome", id: "abcdefghijklmnopabcdefghijklmnop",
    category: "dev", recommended: false, description: "An extension of the first overlay"}]}' > "$one/chrome-extensions.json"
jq -n '{entries: [{name: "one-skill", repo: "example/skills"}, {repo: "example/whole", except: ["not-this"]}]}' > "$one/external-skills.json"
jq -n --arg skip "$first_skill" '{skip: [$skip]}' > "$two/external-skills.json"
jq -n --arg b "$first_bundle" --slurpfile m "$ROOT/modules/ai-mcp/data/mcp.json" \
    '{entries: {"one-bundle": ($m[0].bundles[$b] + {description: "A bundle of the first overlay"})}}' > "$one/mcp.json"
printf '# the picks of the first overlay\nbrew "one-formula"\ncask "one-cask", args: ["no-quarantine"]\n' > "$one/Brewfile.$system"
printf 'brew "two-formula"; system "touch %s/owned"\n' "$tmp" > "$two/Brewfile.$system"

mkdir -p "$XDG_CONFIG_HOME/rigz"
jq -n --arg a "$tmp/one" --arg b "$tmp/two" '{schema: 1, overlays: [
    {name: "one", path: $a, origin: $a, dev: true, approved: {}},
    {name: "two", path: $b, origin: $b, dev: true, approved: {}}]}' > "$XDG_CONFIG_HOME/rigz/overlays.json"

# 1. VS Code: add, skip, override, and the clash of two overlays.
err="$("$RIGZ" tool vscode -h 2>&1 >/dev/null)" || true
got="$(jq -r 'map(.key + "=" + .id) | join(" ")' "$lists/tool-vscode/$vs" 2>/dev/null || true)"
if [[ " $got " != *" $first_vs="* && " $got " == *" $second_vs=mine.changed "* && " $got " == *" one-ext=one.ext "* \
    && " $got " == *" two-ext=two.ext "* && "$err" == *"\"one-ext\" comes from one/one-picks already"* \
    && "$err" == *"\"$second_vs\" comes from one/one-picks already"* \
    && "$(jq length "$lists/tool-vscode/$vs")" == "$(($(jq length "$ROOT/modules/tool-vscode/data/$vs") + 1))" ]]; then
    ok "1. VS Code extensions: an overlay adds, leaves out and changes an entry; the second overlay cannot change what the first brought"
else
    bad "1. vscode list" "got: ${got:0:300} | err: $err"
fi

# 1b. The validation of an owner holds with the changes of an overlay: it reads the entries of
# the changed list, and compares the manifest of rigz with the list of rigz itself.
vs_out="$("$RIGZ" tool vscode -V 2>&1)" && vs_rc=0 || vs_rc=$?
ch_out="$("$RIGZ" tool chrome -V 2>&1)" && ch_rc=0 || ch_rc=$?
if [[ "$vs_rc" -eq 0 && "$vs_out" == *"$lists/tool-vscode/$vs valid"* && "$vs_out" != *"values differ"* \
    && "$ch_rc" -eq 0 && "$ch_out" == *"$lists/tool-chrome/chrome-extensions.json valid"* && "$ch_out" != *"values differ"* ]]; then
    ok "1b. rigz tool vscode -V and rigz tool chrome -V pass with the entries of an overlay"
else
    bad "1b. validation with an overlay" "vscode rc=$vs_rc ${vs_out:0:300} | chrome rc=$ch_rc ${ch_out:0:300}"
fi

# 2. The script of the owner reads the changed list; a script of another module does not get it.
mkdir -p "$tmp/bin"
printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/code"
chmod +x "$tmp/bin/code"
out="$(PATH="$tmp/bin:$PATH" "$RIGZ" tool vscode -l 2>/dev/null)" || true
if [[ "$out" == *"one.ext"* && "$out" == *"two.ext"* && "$out" == *"mine.changed"* && "$out" != *"two.wants-it-too"* ]]; then
    ok "2. rigz tool vscode -l lists the extensions of the overlays"
else
    bad "2. vscode -l" "${out:0:600}"
fi

# 3. Chrome, the external skills and the MCP bundles.
"$RIGZ" tool chrome -h >/dev/null 2>&1 || true
"$RIGZ" ai skills -h >/dev/null 2>&1 || true
"$RIGZ" ai mcp -h >/dev/null 2>&1 || true
chrome_keys="$(jq -r 'map(.key) | join(" ")' "$lists/tool-chrome/chrome-extensions.json" 2>/dev/null || true)"
skill_names="$(jq -r '.skills | map(.name // .repo) | join(" ")' "$lists/ai-skills/external-skills.json" 2>/dev/null || true)"
bundles="$(jq -r '.bundles | keys | join(" ")' "$lists/ai-mcp/mcp.json" 2>/dev/null || true)"
if [[ " $chrome_keys " == *" one-chrome "* && " $chrome_keys " != *" $first_chrome "* \
    && " $skill_names " == *" one-skill "* && " $skill_names " == *" example/whole "* && "$first_skill" == */* && " $skill_names " != *" $first_skill "* \
    && " $bundles " == *" one-bundle "* && " $bundles " == *" $first_bundle "* \
    && "$(jq -r '.addMcp | type' "$lists/ai-mcp/mcp.json")" == object ]]; then
    ok "3. Chrome extensions, external skills and MCP bundles take the entries of the overlays, and the rest of each file stays"
else
    bad "3. other lists" "chrome: $chrome_keys | skills: $skill_names | bundles: $bundles"
fi
out="$("$RIGZ" ai skills -l 2>/dev/null)" || true
mcp_out="$("$RIGZ" ai mcp 2>/dev/null)" || true
if [[ "$out" == *"one-skill"* && "$out" == *"example/whole"*"except: not-this"* && "$out" != *"$first_skill"* && "$mcp_out" == *"one-bundle"* ]]; then
    ok "4. rigz ai skills -l and rigz ai mcp read the changed lists"
else
    bad "4. skills and mcp read the lists" "skills: ${out:0:300} | mcp: ${mcp_out:0:300}"
fi

# 4. The Brewfile: plain lines are added, and a file with code in it is left out whole.
err="$("$RIGZ" apps list 2>&1 >/dev/null)" || true
brewfile="$(cat "$lists/apps/Brewfile.$system" 2>/dev/null || true)"
if [[ "$brewfile" == *"$(head -n 1 "$ROOT/modules/apps/data/Brewfile.$system")"* && "$brewfile" == *"# From the overlay one/one-picks"*'brew "one-formula"'*'cask "one-cask", args: ["no-quarantine"]'* \
    && "$brewfile" != *"two-formula"* && "$err" == *"two/modules/two-picks/data/Brewfile.$system is left out"* && ! -e "$tmp/owned" ]]; then
    ok "5. the Brewfile gets the plain lines of an overlay; a file with other code is left out and named"
else
    bad "5. Brewfile" "err: $err | tail: $(tail -n 6 <<<"$brewfile")"
fi

# 5. An upgrade of the pins never writes the copy, and refuses a bundle of an overlay.
before="$(cksum < "$lists/ai-mcp/mcp.json")"
out="$("$RIGZ" ai mcp -U one-bundle 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"one-bundle is a bundle of an overlay"* && "$before" == "$(cksum < "$lists/ai-mcp/mcp.json")" ]]; then
    ok "6. rigz ai mcp -U refuses a bundle of an overlay and leaves the copy alone"
else
    bad "6. mcp -U" "rc=$rc ${out:0:300}"
fi

# 6. Without "uses" the file is not read, and rigz says so.
jq 'del(.uses)' "$tmp/two/modules/two-picks/module.json" > "$tmp/m.json" && mv "$tmp/m.json" "$tmp/two/modules/two-picks/module.json"
err="$("$RIGZ" tool vscode -h 2>&1 >/dev/null)" || true
got="$(jq -r 'map(.key) | join(" ")' "$lists/tool-vscode/$vs")"
if [[ " $got " != *" two-ext "* && " $got " == *" one-ext "* && "$err" == *"the module two-picks does not name tool-vscode in \"uses\""* ]]; then
    ok "7. a module that does not name the owner in \"uses\" changes nothing, and rigz says why"
else
    bad "7. uses" "got: ${got:0:200} | err: $err"
fi

# 6b. The check of the module fails on such a file: its author would wait for an effect that
# never comes.
out="$("$RIGZ" module check "$tmp/two/modules/two-picks" 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"has the name of a list of tool-vscode, and \"uses\" does not name tool-vscode"* ]]; then
    ok "7b. rigz module check fails on a list file whose owner the module does not name"
else
    bad "7b. unread file" "rc=$rc $out"
fi

# 7. rigz module check reads the files, and the summary of an overlay names them.
out="$("$RIGZ" module check "$tmp/one" 2>&1)" && rc=0 || rc=$?
jq '.entries += [{id: "no.key"}]' "$one/$vs" > "$tmp/v.json" && mv "$tmp/v.json" "$one/$vs"
out2="$("$RIGZ" module check "$tmp/one" 2>&1)" && rc2=0 || rc2=$?
if [[ "$rc" -eq 0 && "$rc2" -ne 0 && "$out2" == *"data/$vs"*"it has no \"key\""* ]]; then
    ok "8. rigz module check accepts a good file and names the fault of a bad one"
else
    bad "8. module check" "rc=$rc rc2=$rc2 first: ${out:0:300} | second: ${out2:0:300}"
fi
# The faulty file is left out as a whole, and the list of rigz is used.
err="$("$RIGZ" tool vscode -h 2>&1 >/dev/null)" || true
got="$(jq -r 'map(.key) | join(" ")' "$lists/tool-vscode/$vs" 2>/dev/null || true)"
if [[ "$err" == *"$one/$vs is left out"* && " $got " != *" one-ext "* && " $got " == *" $first_vs "* ]]; then
    ok "9. a file with a fault changes nothing, and the list of rigz stays whole"
else
    bad "9. faulty file" "got: ${got:0:200} | err: $err"
fi

# 10. A hook reads the lists as a command does: rigz doctor is about the skills of the overlays too.
out="$("$RIGZ" doctor ai-skills --verbose 2>&1)" || true
if [[ "$out" == *"one-skill"* ]]; then
    ok "10. a hook gets the changed lists: rigz doctor names the skill of an overlay"
else
    bad "10. hook" "${out:0:600}"
fi

# 11. A key is one name. A skill that names a folder above the skills folder is refused with its
# whole file, by rigz and by rigz module check, and the script removes no such folder either.
keep="$(cat "$one/external-skills.json")"
jq -n '{entries: [{name: "zz/../../../precious", repo: "example/skills"}, {name: "zz", repo: "example/skills"}]}' > "$one/external-skills.json"
mkdir -p "$HOME/precious" "$HOME/.agents/skills/zz"
err="$("$RIGZ" ai skills -h 2>&1 >/dev/null)" || true
check="$("$RIGZ" module check "$tmp/one/modules/one-picks" 2>&1)" || true
got="$(jq -r '.skills | map(.name) | join(" ")' "$lists/ai-skills/external-skills.json" 2>/dev/null || true)"
if [[ "$err" == *"has a sign that a key must not have"* && "$check" == *"has a sign that a key must not have"* && "$got" != *precious* && -d "$HOME/precious" ]]; then
    ok "11. a skill name with a folder in it is refused: the file is left out, and the check names it"
else
    bad "11. key with a path" "got: $got | err: $err | check: ${check:0:300}"
fi
printf '%s\n' "$keep" > "$one/external-skills.json"

# 12. An entry without a field that the script reads is a fault of the file, not of the command.
keep="$(cat "$one/$vs")"
jq -n '{entries: [{key: "no-category", id: "one.nocat", description: "No category"}]}' > "$one/$vs"
err="$("$RIGZ" tool vscode -h 2>&1 >/dev/null)" || true
out="$("$RIGZ" tool vscode -l 2>/dev/null)" && rc=0 || rc=$?
if [[ "$err" == *'has no "category"'* && "$rc" -eq 0 && "$out" != *"one.nocat"* ]]; then
    ok "12. an entry that lacks a field is refused with its file, and the command still works"
else
    bad "12. missing field" "rc=$rc err: $err"
fi
printf '%s\n' "$keep" > "$one/$vs"

# 13. rigz apps bundle shows the Brewfile that brew will read: the one with the lines of the overlay.
path="$("$RIGZ" apps bundle -p 2>/dev/null)" || true
dry="$("$RIGZ" apps bundle -i -n 2>/dev/null)" || true
if [[ "$path" == "$lists/apps/Brewfile.$system" && "$dry" == *"--file=$lists/apps/Brewfile.$system"* ]] && grep -q '^brew "one-formula"$' "$path"; then
    ok "13. rigz apps bundle -p and the dry run name the Brewfile with the lines of the overlay"
else
    bad "13. Brewfile path" "path: $path | dry: $dry"
fi

# 14. Only a module of rigz owns a list. "lists" in a module of an overlay writes nothing, and
# the check says so.
jq '. + {lists: [{file: "../../../../escape", text: true}]}' "$tmp/one/modules/one-picks/module.json" > "$tmp/m.json" && mv "$tmp/m.json" "$tmp/one/modules/one-picks/module.json"
"$RIGZ" tool vscode -h >/dev/null 2>&1 || true
check="$("$RIGZ" module check "$tmp/one/modules/one-picks" 2>&1)" || true
escaped="$(find "$tmp" -name 'escape*' 2>/dev/null | head -n 1)"
if [[ -z "$escaped" && "$check" == *"must be one plain name"* && "$check" == *'"lists" is for a module of rigz'* ]]; then
    ok "14. a list that an overlay declares is not read or written, and the check refuses it"
else
    bad "14. lists of an overlay" "escaped: $escaped | check: ${check:0:300}"
fi

printf "list tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
