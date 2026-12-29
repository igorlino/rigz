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
installed() { mkdir -p "$skills/$1" && printf -- '---\nname: %s\ndescription: a test skill\n---\n' "$1" > "$skills/$1/SKILL.md"; }
left() { jq -r '.left | keys | join(" ")' "$record" 2>/dev/null || echo "no record"; }

# 1. The first run records the keys and finds nothing.
with_skill
installed left-demo
installed mine-alone
"$RIGZ" ai skills -h >/dev/null 2>&1 || true
if [[ "$(left)" == "" ]] && jq -e '.known | index("left-demo")' "$record" >/dev/null; then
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
installed two-demo
jq -n '{entries: [{name: "left-demo", repo: "example/skills"}, {name: "two-demo", repo: "example/skills"}]}' > "$data/external-skills.json"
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
if [[ "$rc" -eq 0 && ! -e "$skills/left-demo" && ! -e "$skills/two-demo" && -f "$skills/mine-alone/SKILL.md" && "$out" == *"Removed left-demo"* ]]; then
    ok "5. -p -y removes what left the list, and leaves a skill that was never in it"
else
    bad "5. prune" "rc=$rc $out | $(ls "$skills")"
fi

# 6. What is removed is not named again.
out="$("$RIGZ" ai skills -c 2>&1)" || true
[[ "$out" != *"left the list"* ]] && ok "6. after the removal the check has no note" || bad "6. note stays" "$(grep 'left the list' <<<"$out")"

printf "left tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
