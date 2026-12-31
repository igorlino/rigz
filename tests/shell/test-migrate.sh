#!/usr/bin/env bash
# shellcheck disable=SC2015  # "cond && ok || bad": ok always succeeds
# rigz migrate, with the real binary and a home folder that looks like a machine of the old tool:
# its block in ~/.zshrc, its shims, its configuration and its state. The test proves that the
# migration copies and never deletes, keeps a copy of each file that it replaces, leaves the
# files of the person alone, and changes nothing on a second run.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

# GNU stat first: with -f it prints the file system, and does not fail.
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# shellcheck source=tests/shell/rigz-bin.sh
source "$ROOT/tests/shell/rigz-bin.sh"
rigz_test_bin "$tmp"
export HOME="$tmp/home" RIGZ_NONINTERACTIVE=1
# justz, when the machine has it, reads and writes below the folder of the test only.
export JUSTZ_SHIM_DIR="$tmp/home/.local/bin" JUSTZ_CONFIG_DIR="$tmp/justz-config"
unset RIGZ_SHIM_DIR RIGZ_ZSHRC
# justz gives no shim for a name that another folder of PATH has: the machine of a developer has
# its own tz there.
PATH="$(tr ':' '\n' <<<"$PATH" | while IFS= read -r d; do [[ -e "$d/tz" || -e "$d/tzh" ]] || printf '%s\n' "$d"; done | paste -sd: -)"
export PATH
# With justz the old name becomes a shim of justz on files of rigz; without it, a plain script.
with_justz=0
command -v justz >/dev/null 2>&1 && with_justz=1
old_name_ok() {
    if [[ "$with_justz" == 1 ]]; then
        grep -q 'exec justz --as tz "\$@"' "$1/tz" && grep -q 'justz --as tzh' "$1/tzh" && [[ "$(jq -r 'has("tz")' "$2/rigz/names.json")" == true ]]
    else
        grep -q 'exec rigz "\$@"' "$1/tz" && grep -q 'exec rigz help "\$@"' "$1/tzh"
    fi
}
cfg="$XDG_CONFIG_HOME" state="$XDG_STATE_HOME" bin="$HOME/.local/bin" old="/old/checkout"
mkdir -p "$bin" "$cfg/tz" "$state/tz/phone" "$state/tz/other" "$XDG_CACHE_HOME/tz" "$HOME/.agents/skills/tz-cli"

# 1. A machine without the old tool.
out="$("$RIGZ" migrate 2>&1)" && rc=0 || rc=$?
rmdir "$cfg/tz" "$state/tz/phone" "$state/tz/other" "$state/tz" "$XDG_CACHE_HOME/tz" "$HOME/.agents/skills/tz-cli"
out="$("$RIGZ" migrate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"Nothing of the old tool is on this machine."* ]]; then
    ok "1. a machine without the old tool has nothing to migrate"
else
    bad "1. empty machine" "rc=$rc $out"
fi

# The old machine.
mkdir -p "$cfg/tz" "$state/tz/phone" "$state/tz/other" "$XDG_CACHE_HOME/tz" "$HOME/.agents/skills/tz-cli" "$cfg/rigz"
echo '{"phones": []}' > "$cfg/tz/phones.json"
chmod 600 "$cfg/tz/phones.json"
echo '{"old": true}' > "$cfg/tz/vscode-extra.json"
echo '{"new": true}' > "$cfg/rigz/vscode-extra.json"
echo "run" > "$state/tz/phone/runs.log"
ln -s runs.log "$state/tz/phone/latest"
echo "x" > "$state/tz/other/file"
echo "# skill" > "$HOME/.agents/skills/tz-cli/SKILL.md"
cat > "$HOME/.zshrc" <<ZSH
export EDITOR=vim
# eza aliases (managed by toolz)
source "\$HOME/.config/eza/aliases.zsh"
# toolz global runner & completion (managed by toolz)
unalias tz s-claude s-agy s-antigravity s-codex s-copilot sbx-claude sbx-agy 2>/dev/null || true
tz() { "\$HOME/.local/bin/tz" "\$@"; }
s-claude() { bash "$old/scripts/ai/claude.sh" -r -s seatbelt "\$@"; }
sbx-claude() { bash "$old/scripts/ai/claude.sh" -r -s sbx "\$@"; }
command -v justz >/dev/null 2>&1 && eval "\$(justz completions zsh)"
unalias gk 2>/dev/null || true
alias mine='echo mine'
ZSH
chmod 640 "$HOME/.zshrc"
printf '#!/bin/sh\n# managed by justz; remove it with: justz shim remove tz\nexec justz --as tz "$@"\n' > "$bin/tz"
printf '#!/usr/bin/env bash\nexec bash "%s/scripts/ai/claude.sh" -r -s seatbelt "$@"\n' "$old" > "$bin/s-claude"
printf '#!/usr/bin/env bash\nexec bash "%s/scripts/ai/agy.sh" -r -s sbx "$@"\n' "$old" > "$bin/sbx-agy"
ln -s "$bin/sbx-agy" "$bin/sbx-antigravity"
printf '#!/usr/bin/env bash\nexec bash "%s/scripts/ai/gemini.sh" -r -s seatbelt "$@"\n' "$old" > "$bin/s-gemini"
printf '#!/usr/bin/env bash\necho "my own codex wrapper"\n' > "$bin/s-codex"
printf '#!/usr/bin/env bash\necho "my own gk"\n' > "$bin/gk"
chmod +x "$bin"/*
before="$(cd "$HOME" && find . "$cfg" "$state/tz" -type f -o -type l | sort | xargs ls -la 2>/dev/null | awk '{print $1, $5, $NF}')"

# 2. A dry run changes nothing and lists every item.
out="$("$RIGZ" migrate -n 2>&1)" && rc=0 || rc=$?
after="$(cd "$HOME" && find . "$cfg" "$state/tz" -type f -o -type l | sort | xargs ls -la 2>/dev/null | awk '{print $1, $5, $NF}')"
if [[ "$rc" -eq 0 && "$before" == "$after" && ! -e "$state/rigz/modules" \
    && "$out" == *"copy $cfg/tz/phones.json to $cfg/rigz/phones.json"* \
    && "$out" == *"leave $cfg/tz/vscode-extra.json: the new place has it already"* \
    && "$out" == *"copy $state/tz/phone to $state/rigz/modules/tool-phone"* \
    && "$out" == *"leave $state/tz/other: no module of rigz reads it"* \
    && "$out" == *"replace $HOME/.zshrc (7 lines of the old tool go"* \
    && "$out" == *"replace $bin/tz "*"replace $bin/s-claude "*"replace $bin/sbx-agy "*"replace $bin/sbx-antigravity "*"replace $bin/s-gemini "* \
    && "$out" != *"$bin/s-codex"* && "$out" != *"$bin/gk"* && "$out" == *"rigz ai skills -i"* && "$out" == *"changes would be made. Run: rigz migrate"* ]]; then
    ok "2. migrate -n lists the copies, the replacements and what stays, and changes nothing"
else
    bad "2. dry run" "rc=$rc same=$([[ "$before" == "$after" ]] && echo yes || echo no) $out"
fi
json="$("$RIGZ" migrate -n -j 2>/dev/null)"
if [[ "$(jq -r '.dryRun' <<<"$json")" == true && "$(jq -r '.todo' <<<"$json")" == 8 \
    && "$(jq -r '[.items[] | select(.kind == "shim")] | length' <<<"$json")" == 5 && "$(jq -r '[.items[] | select(.done)] | length' <<<"$json")" == 0 ]]; then
    ok "3. migrate -n -j gives the items as JSON"
else
    bad "3. JSON of the dry run" "$(jq -c '{dryRun, todo, n: (.items | length)}' <<<"$json")"
fi

# 3. Without a terminal and without --yes nothing happens; an old variable is named.
out="$(TZ_RTK_BRIEF=1 "$RIGZ" migrate 2>&1)" && rc=0 || rc=$?
after="$(cd "$HOME" && find . "$cfg" "$state/tz" -type f -o -type l | sort | xargs ls -la 2>/dev/null | awk '{print $1, $5, $NF}')"
if [[ "$rc" -eq 3 && "$before" == "$after" && "$out" == *"TZ_RTK_BRIEF is now RIGZ_RTK_BRIEF"* && "$out" == *"TZ_RTK_BRIEF is the name of the old tool and is still read"* ]]; then
    ok "4. without a person migrate ends with 3 and changes nothing; an old variable is named with its new name"
else
    bad "4. no terminal" "rc=$rc $out"
fi

# 4. The migration.
out="$("$RIGZ" migrate -y 2>&1)" && rc=0 || rc=$?
kept="$(find "$state/rigz/changed" -type d -name migrate | head -n 1)"
zshrc="$(cat "$HOME/.zshrc")"
if [[ "$rc" -eq 0 && "$out" == *"8 changes made"* \
    && "$(cat "$cfg/rigz/phones.json")" == '{"phones": []}' && "$(mode_of "$cfg/rigz/phones.json")" == 600 \
    && "$(cat "$cfg/rigz/vscode-extra.json")" == '{"new": true}' && -f "$cfg/tz/phones.json" && -f "$state/tz/phone/runs.log" \
    && "$(cat "$state/rigz/modules/tool-phone/runs.log")" == run && -L "$state/rigz/modules/tool-phone/latest" && ! -e "$state/rigz/modules/other" ]]; then
    ok "5. the configuration and the state are copied with their modes and links; nothing is written over, and the old files stay"
else
    bad "5. copies" "rc=$rc $out"
fi
if [[ "$zshrc" == *"export EDITOR=vim"* && "$zshrc" == *"# eza aliases (managed by toolz)"* && "$zshrc" == *"alias mine='echo mine'"* \
    && "$zshrc" != *"scripts/ai/claude.sh"* && "$zshrc" != *"justz completions"* && "$zshrc" != *"unalias gk"* && "$zshrc" != *"toolz global runner"* \
    && "$zshrc" == *'eval "$(rigz shell init zsh)"'* && "$(grep -c 'rigz shell init zsh' "$HOME/.zshrc")" == 1 \
    && "$(mode_of "$HOME/.zshrc")" == 640 && "$(grep -c 'scripts/ai/claude.sh' "$kept/.zshrc")" == 2 ]]; then
    ok "6. the lines of the old tool leave ~/.zshrc, the block of rigz comes once, every other line and the mode stay, and the old file is kept"
else
    bad "6. startup file" "$zshrc"
fi
if old_name_ok "$bin" "$state" && [[ "$(cat "$bin/s-claude")" == *'exec rigz ai claude -r -s seatbelt "$@"'* \
    && "$(cat "$bin/sbx-antigravity")" == *'exec rigz ai agy -r -s sbx "$@"'* && ! -L "$bin/sbx-antigravity" && ! -e "$bin/s-gemini" \
    && "$(cat "$bin/s-codex")" == *"my own codex wrapper"* && "$(cat "$bin/gk")" == *"my own gk"* && "$out" == *"s-codex was not written by rigz, so it is kept"* \
    && "$(cat "$kept/tz")" == *"justz --as tz"* && "$(cat "$kept/s-gemini")" == *"gemini.sh"* && -L "$kept/sbx-antigravity" && "$out" == *"Move it, then run: rigz setup core ai-launchers"* ]]; then
    ok "7. the old shims are kept and replaced by those of rigz, tz is the old name of rigz, and a file of the person stays"
else
    bad "7. shims" "$(ls -la "$bin" "$kept" 2>&1) | $out"
fi

# 5. A second run changes nothing.
snapshot="$(cat "$HOME/.zshrc" "$bin"/*)"
out="$("$RIGZ" migrate -y 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"Nothing to change."* && "$snapshot" == "$(cat "$HOME/.zshrc" "$bin"/*)" && "$(find "$state/rigz/changed" -type d -name migrate | wc -l | tr -d ' ')" == 1 ]]; then
    ok "8. a second run changes nothing"
else
    bad "8. second run" "rc=$rc $out"
fi

# 6. The uninstall of rigz takes the old names away again.
bash -c 'source "$RIGZ_LIB/shell-setup.sh"; shell_shims_remove'
if [[ ! -e "$bin/tz" && ! -e "$bin/tzh" && ! -d "$state/rigz/names/tz" && ! -e "$bin/s-claude" && -f "$bin/s-codex" && -f "$bin/gk" ]]; then
    ok "9. the removal of the shims of rigz removes tz too, and no file of the person"
else
    bad "9. removal" "$(ls "$bin")"
fi

# 7. The skill: rigz-cli takes the place of tz-cli.
out="$(RIGZ_SETUP_SKIP_INSTALLS=1 bash "$ROOT/modules/ai-skills/skills.sh" -i -s rigz-cli 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && -f "$HOME/.agents/skills/rigz-cli/SKILL.md" && ! -e "$HOME/.agents/skills/tz-cli" && "$out" == *"tz-cli"*"removed: rigz-cli takes its place"* ]]; then
    ok "10. the install of rigz-cli removes tz-cli"
else
    bad "10. skill" "rc=$rc $out"
fi
out="$("$RIGZ" migrate -n 2>&1)"
[[ "$out" != *"tz-cli"* ]] && ok "11. migrate no longer names the old skill" || bad "11. old skill still named" "$out"

# 12. The old tool registered its name with justz. The migration takes that entry away, and the
# old name becomes a shim of justz on the files of rigz: a bare command name works as it did. A
# second run finds nothing, though the shim has the text of the old one. A machine that migrated
# while the old name was a plain script gets the same on the next run.
if command -v justz >/dev/null 2>&1 && command -v just >/dev/null 2>&1; then
    j="$tmp/j"
    mkdir -p "$j/home/.local/bin" "$j/old" "$j/cfg" "$j/state" "$j/cache" "$j/bin"
    ln -s "$RIGZ" "$j/bin/rigz"
    printf '[doc("Say hi")]\nhi:\n    @echo hi\n' > "$j/old/justfile"
    (
        export HOME="$j/home" XDG_CONFIG_HOME="$j/cfg" XDG_STATE_HOME="$j/state" XDG_CACHE_HOME="$j/cache"
        export JUSTZ_SHIM_DIR="$j/home/.local/bin" JUSTZ_CONFIG_DIR="$j/cfg/justz"
        export PATH="$JUSTZ_SHIM_DIR:$j/bin:$PATH"
        mine="$j/state/rigz/names/tz/justfile"
        owner() { justz shim list --json | jq -r '.shims[] | select(.name == "tz") | .justfile'; }
        justz shim add "$j/old" --name tz --suffix h >/dev/null 2>&1
        plan="$("$RIGZ" migrate -n 2>&1)" || true
        "$RIGZ" migrate -y >/dev/null 2>&1 && rc=0 || rc=$?
        first="$(owner)"
        again="$("$RIGZ" migrate -n 2>&1)" || true
        bare="$(cd "$j" && tz git -h 2>&1)" || true
        which="$(tz --which git 2>&1)" || true
        # The machine that migrated before: plain scripts, and the entry of the old tool.
        justz shim remove tz >/dev/null 2>&1
        rm -f "$j/state/rigz/names.json"
        printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz "$@"\n' > "$JUSTZ_SHIM_DIR/tz"
        printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz help "$@"\n' > "$JUSTZ_SHIM_DIR/tzh"
        chmod +x "$JUSTZ_SHIM_DIR/tz" "$JUSTZ_SHIM_DIR/tzh"
        jq -n --arg f "$j/old/justfile" '{shims: [{name: "tz", justfile: $f, suffix: "h"}]}' > "$JUSTZ_CONFIG_DIR/shims.json"
        # With -j, standard output holds the JSON alone: what the steps and justz print is for people.
        late_json="$("$RIGZ" migrate -y -j 2>/dev/null)" && late_rc=0 || late_rc=$?
        late="$(owner)"
        if [[ "$rc" -eq 0 && "$plan" == *"shim list of justz"*"justz shim remove tz"* && "$first" -ef "$mine" && "$again" == *"Nothing"* \
            && "$bare" == *"Usage: rigz tool git"* && "$which" == "tool git" \
            && "$late_rc" -eq 0 && "$late" -ef "$mine" && "$(jq -r '.items | length > 0' <<<"$late_json" 2>/dev/null)" == true && ! -e "$JUSTZ_SHIM_DIR/tz.rigz-old" ]] && grep -q 'justz --as tz' "$JUSTZ_SHIM_DIR/tz"; then
            exit 0
        fi
        echo "rc=$rc first=$first late=$late_rc/$late json=${late_json:0:120} which=$which | $plan | $again | ${bare:0:200}" >&2
        exit 1
    ) && ok "12. the entry of the old tool in the list of justz goes, and tz becomes a shim of justz on the files of rigz, also on a machine that migrated before" \
        || bad "12. the entry of justz" "see above"
else
    echo "  ⏭ 12. the entry of the old tool in the list of justz (skipped, needs just and justz)"
fi

printf "migrate tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
