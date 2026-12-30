#!/usr/bin/env bash
# shellcheck disable=SC2015  # "cond && ok || bad": ok always succeeds
# The command name of an overlay, through the real binary, just and justz: an overlay names a
# command in "cli" of a module, rigz writes files for it and asks justz for a shim, and the name
# then runs rigz. The shims and the list of justz go below the folder of the test.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

# The feature is a shim of justz. A machine without just or justz (the WSL2 job) skips the test by
# name, as test-rigz-run.sh does; the check jobs on macOS and Ubuntu have both and run it.
for tool in just justz; do
    command -v "$tool" >/dev/null 2>&1 || { echo "  ⏭ command name tests (skipped, needs $tool)"; exit 0; }
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# shellcheck source=tests/shell/rigz-bin.sh
source "$ROOT/tests/shell/rigz-bin.sh"
rigz_test_bin "$tmp"
export HOME="$tmp/home" JUSTZ_SHIM_DIR="$tmp/shims" JUSTZ_CONFIG_DIR="$tmp/justz-config"
mkdir -p "$HOME" "$JUSTZ_SHIM_DIR" "$XDG_CONFIG_HOME/rigz"
# The shim starts "justz" and the recipes start "rigz": both by name.
mkdir -p "$tmp/bin"
ln -s "$RIGZ" "$tmp/bin/rigz"
# justz gives no shim for a name that another folder of PATH has: the machine of a developer has
# its own tz there, and may have a program with the name of the test.
PATH="$(tr ':' '\n' <<<"$PATH" | while IFS= read -r d; do [[ -e "$d/tz" || -e "$d/tzh" || -e "$d/kit" || -e "$d/kith" ]] || printf '%s\n' "$d"; done | paste -sd: -)"
export PATH="$JUSTZ_SHIM_DIR:$tmp/bin:$PATH"

mod="$tmp/one/modules/kit-tools"
mkdir -p "$mod"
manifest() { jq -n --arg cli "$1" '{id: "kit-tools", groups: {kit: {label: "Tools of the overlay", title: "Tools of the overlay",
    commands: {hello: {desc: "Say hello", args: [{name: "-h, --help", desc: "Show help message"}]}}}}}
    | if $cli == "" then . else .cli = $cli end' > "$mod/module.json"; }
printf '#!/usr/bin/env bash\necho "hello from the overlay: $*"\n' > "$mod/hello.sh"
chmod +x "$mod/hello.sh"
manifest kit
jq -n --arg a "$tmp/one" '{schema: 1, overlays: [{name: "one", path: $a, origin: $a, dev: true, approved: {}}]}' \
    > "$XDG_CONFIG_HOME/rigz/overlays.json"
record="$XDG_STATE_HOME/rigz/names.json"

# 1. The check says that the name is not in place, and writes nothing.
out="$("$RIGZ" overlay names -c 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"kit"*"is not in place (run: rigz overlay names)"* && ! -e "$JUSTZ_SHIM_DIR/kit" ]]; then
    ok "1. the check names a command name that is not in place, and writes nothing"
else
    bad "1. check before" "rc=$rc $out"
fi

# 2. rigz writes the files and the shim, with the name in the registry.
out="$("$RIGZ" overlay names 2>&1)" && rc=0 || rc=$?
gen="$XDG_STATE_HOME/rigz/names/kit"
if [[ "$rc" -eq 0 && -x "$JUSTZ_SHIM_DIR/kit" && -x "$JUSTZ_SHIM_DIR/kith" && "$(jq -r .cli "$gen/config/commands.json")" == kit \
    && "$(jq -r .kit "$record")" == one ]] && grep -q 'rigz kit hello' "$gen/just/kit.just" && ! grep -q RIGZ_ROOT "$gen/justfile"; then
    ok "2. rigz overlay names writes the files and the two shims, and every recipe starts rigz"
else
    bad "2. names" "rc=$rc $out | $(ls "$JUSTZ_SHIM_DIR" 2>&1)"
fi

# 3. The name runs a command of the overlay and one of rigz, with the arguments and the exit code.
out="$(cd "$tmp" && kit kit hello one two 2>&1)" && rc=0 || rc=$?
core="$(cd "$tmp" && kit overlay list 2>&1)" && core_rc=0 || core_rc=$?
"$RIGZ" nope >/dev/null 2>&1 && want_rc=0 || want_rc=$?
(cd "$tmp" && kit apps bundle --nope >/dev/null 2>&1) && bad_rc=0 || bad_rc=$?
"$RIGZ" apps bundle --nope >/dev/null 2>&1 && same_rc=0 || same_rc=$?
if [[ "$rc" -eq 0 && "$out" == *"hello from the overlay: one two"* && "$core_rc" -eq 0 && "$core" == *one* && "$bad_rc" -eq "$same_rc" && "$bad_rc" -ne 0 && "$want_rc" -ne 0 ]]; then
    ok "3. the name runs a command of the overlay and one of rigz, with the arguments and the exit code of rigz"
else
    bad "3. run" "rc=$rc $out | core=$core_rc $core | bad=$bad_rc same=$same_rc"
fi

# 4. Its help is that of justz, under the name.
out="$(cd "$tmp" && kit help 2>&1)" || true
one="$(cd "$tmp" && kith kit hello 2>&1)" || true
if [[ "$out" == *"kit (rigz)"*"rigz with the overlay one. Its setup, update and doctor work on the whole machine."*"From overlays"*"kit "*"Tools of the overlay"*"Commands"* \
    && "$one" == *"kit kit hello"*"Say hello"* ]]; then
    ok "4. the help says what the name is, shows the groups under it, and the second name the help of one command"
else
    bad "4. help" "$(head -n 12 <<<"$out") | $(head -n 5 <<<"$one")"
fi

# 4b. justz finds the files in step: every recipe has its entry in the registry.
out="$(cd "$gen" && justz check 2>&1)" || true
[[ "$out" == *"justz check: 0 errors"* ]] && ok "4b. justz check finds no error in the files of the name" || bad "4b. justz check" "$(grep -E 'error|justz check:' <<<"$out" | head -n 8)"

# 4c. The completion of zsh for the name is a file of rigz, and the startup code of the shell
# sources it where compdef exists.
comp="$XDG_STATE_HOME/rigz/names/completion.zsh"
init="$("$RIGZ" shell init zsh 2>/dev/null)" || true
if grep -q 'compdef _justz_complete.* kit kith' "$comp" 2>/dev/null && [[ "$init" == *'(( $+functions[compdef] )) && source '*"names/completion.zsh"* ]]; then
    ok "4c. the completion for the name is written, and rigz shell init zsh sources it"
else
    bad "4c. completion" "$(tail -n 3 "$comp" 2>&1) | $(tail -n 2 <<<"$init")"
fi
# 4c2. bash has the same: a file of rigz, which rigz shell init bash sources.
comp_bash="$XDG_STATE_HOME/rigz/names/completion.bash"
init="$("$RIGZ" shell init bash 2>/dev/null)" || true
if grep -q 'complete -F _justz_complete.* kit kith' "$comp_bash" 2>/dev/null && [[ "$init" == *"source '$comp_bash'"* ]]; then
    ok "4c2. the completion of bash for the name is written, and rigz shell init bash sources it"
else
    bad "4c2. completion of bash" "$(tail -n 3 "$comp_bash" 2>&1) | $(tail -n 2 <<<"$init")"
fi
# A machine that got its names from an older rigz has the file for zsh only.
rm -f "$comp_bash"
"$RIGZ" shell init bash >/dev/null 2>&1 || true
[[ -s "$comp_bash" ]] && ok "4c3. rigz shell init bash writes the file where only that of zsh is" || bad "4c3. the file of bash comes back" "$(ls "$XDG_STATE_HOME/rigz/names")"

# 4c4. The help of the name says whose lists the overlay changes. The line is in no manifest,
# so a new data file alone must reach it, with the next run of rigz.
jq '.uses = ["tool-chrome"]' "$mod/module.json" > "$mod/module.json.new" && mv "$mod/module.json.new" "$mod/module.json"
"$RIGZ" overlay names >/dev/null 2>&1 || true
before="$(jq -r .tagline "$gen/config/commands.json")"
mkdir -p "$mod/data"
printf '{"skip":["none-such"]}\n' > "$mod/data/chrome-extensions.json"
"$RIGZ" overlay list >/dev/null 2>&1 || true
"$RIGZ" doctor kit-tools >/dev/null 2>&1 || true
after="$(jq -r .tagline "$gen/config/commands.json")"
if [[ "$before" == "rigz with the overlay one. Its setup, update and doctor work on the whole machine." \
    && "$after" == "rigz with the overlay one, which changes the lists of tool-chrome. Its setup, update and doctor work on the whole machine." ]]; then
    ok "4c4. the help of the name names the module whose list the overlay changes"
else
    bad "4c4. lists in the help" "$before | $after"
fi
rm -rf "$mod/data"
manifest kit
"$RIGZ" overlay names >/dev/null 2>&1 || true

# 4c5. A change of a manifest reaches the help of the name without "rigz overlay names": the
# author runs the help or "rigz module" next, or types the bare name or a bare group of it.
# The second name (kith) is justz alone, and shows what one of these runs left.
describe() { jq --arg d "$1" '.groups.kit.commands.hello.desc = $d' "$mod/module.json" > "$mod/module.json.new" && mv "$mod/module.json.new" "$mod/module.json"; }
described() { jq -r '.groups.kit.commands.hello.desc // empty' "$gen/config/commands.json"; }
describe "Say one"; "$RIGZ" help >/dev/null 2>&1 || true; by_help="$(described)"
describe "Say two"; "$RIGZ" module check "$mod" >/dev/null 2>&1 || true; by_module="$(described)"
describe "Say three"; by_name="$(cd "$tmp" && kit 2>&1)" || true; after_name="$(described)"
describe "Say four"; by_group="$(cd "$tmp" && kit kit 2>&1)" || true
by_second="$(cd "$tmp" && kith kit hello 2>&1)" || true
if [[ "$by_help" == "Say one" && "$by_module" == "Say two" && "$after_name" == "Say three" && "$by_name" == *"kit (rigz)"* \
    && "$by_group" == *"Say four"* && "$by_second" == *"Say four"* ]]; then
    ok "4c5. the help, rigz module, the bare name and a bare group bring the help of the name in step with a changed manifest"
else
    bad "4c5. in step" "help=$by_help module=$by_module name=$after_name | $(head -n 8 <<<"$by_group") | $(head -n 5 <<<"$by_second")"
fi
manifest kit
"$RIGZ" overlay names >/dev/null 2>&1 || true

# 4d. The help as JSON names the command, so that an agent knows that it and rigz are one program.
out="$("$RIGZ" help -j 2>/dev/null)" || true
if [[ "$(jq -r '.names[0] | .name + " " + .overlay + " " + .same' <<<"$out" 2>/dev/null)" == "kit one rigz" && "$(jq -r '.cli' <<<"$out")" == rigz \
    && "$(jq -r '[.groups[].name] | index("kit") != null' <<<"$out")" == true ]]; then
    ok "4d. rigz help -j names the command name and its overlay, beside the commands"
else
    bad "4d. help -j" "$(head -c 300 <<<"$out")"
fi

# 5. The check is content now, and a second run changes nothing.
out="$("$RIGZ" overlay names -c 2>&1)" && rc=0 || rc=$?
again="$("$RIGZ" overlay names 2>&1)" && again_rc=0 || again_rc=$?
[[ "$rc" -eq 0 && "$again_rc" -eq 0 && "$again" == *"up to date"* ]] && ok "5. the check passes, and a second run finds the name up to date" || bad "5. again" "rc=$rc $out | $again"

# 6. A name that a file of another program has is not taken.
manifest other
printf '#!/bin/sh\necho mine\n' > "$JUSTZ_SHIM_DIR/other"
chmod +x "$JUSTZ_SHIM_DIR/other"
out="$("$RIGZ" overlay names 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$(cat "$JUSTZ_SHIM_DIR/other")" == *"echo mine"* && "$out" == *"does not get the command name other"* && ! -e "$JUSTZ_SHIM_DIR/kit" ]]; then
    ok "6. a name that another program has stays its own, and the old name of the overlay is removed"
else
    bad "6. taken" "rc=$rc $out | $(ls "$JUSTZ_SHIM_DIR")"
fi
rm -f "$JUSTZ_SHIM_DIR/other"

# 6b. A name that another project of justz has stays with it: the check ends with 3, because
# only a person can settle that.
mkdir -p "$tmp/theirs"
printf '[doc("Say hi")]\nhi:\n    @echo hi\n' > "$tmp/theirs/justfile"
justz shim add "$tmp/theirs" --name theirs >/dev/null 2>&1
manifest theirs
"$RIGZ" overlay names -c >/dev/null 2>&1 && rc=0 || rc=$?
"$RIGZ" overlay names >/dev/null 2>&1 && sync_rc=0 || sync_rc=$?
if [[ "$rc" -eq 3 && "$sync_rc" -ne 0 && "$(justz shim list --json | jq -r '.shims[] | select(.name == "theirs") | .justfile')" == *"/theirs/justfile" ]]; then
    ok "6b. a name of another project of justz is left with it, and the check ends with 3"
else
    bad "6b. another project" "rc=$rc sync=$sync_rc $(justz shim list 2>&1)"
fi

# 7. A name of rigz or of its tools is a fault of the manifest.
manifest justz
out="$("$RIGZ" module check "$mod" 2>&1)" && rc=0 || rc=$?
[[ "$rc" -ne 0 && "$out" == *"is taken by rigz"* ]] && ok "7. rigz module check refuses a name of rigz or of its tools" || bad "7. reserved" "rc=$rc $out"

# 8. Without the key the overlay has no name, and rigz removes what it wrote.
manifest kit
"$RIGZ" overlay names >/dev/null 2>&1 || true
manifest ""
out="$("$RIGZ" overlay names 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && ! -e "$JUSTZ_SHIM_DIR/kit" && ! -e "$JUSTZ_SHIM_DIR/kith" && ! -d "$gen" && ! -e "$comp" && ! -e "$comp_bash" && "$(jq -r 'length' "$record")" == 0 ]] \
    && [[ "$("$RIGZ" shell init zsh 2>/dev/null)" != *completion.zsh* ]]; then
    ok "8. an overlay that names no command any more loses the shims and the files"
else
    bad "8. removal" "rc=$rc $out | $(ls "$JUSTZ_SHIM_DIR") | $(cat "$record")"
fi

# 9. The files for the author of an overlay are a project of justz of their own. A bare just shows
# one page: the recipes of the folder, then the commands of rigz as a group of their own and the
# groups of rigz, because the registry of the folder imports that of rigz. The justfile imports
# the recipes of rigz, so a command of rigz runs in the folder too, and a group without a command
# shows its page under the name of the folder: it never runs the first command of the group.
# justz check there reports nothing about the commands of rigz.
mkdir -p "$tmp/author/modules"
cp -R "$ROOT/templates/overlay/." "$tmp/author/"
"$RIGZ" help >/dev/null 2>&1 || true
out="$(cd "$tmp/author" && just 2>&1)" || true
ran="$(cd "$tmp/author" && just overlay list 2>&1)" || true
grp="$(cd "$tmp/author" && just tool 2>&1)" || true
one="$(cd "$tmp/author" && just tool git -h 2>&1)" || true
alone="$(cd "$tmp/author" && XDG_STATE_HOME="$tmp/none" just --summary 2>&1)" || true
own="$(cd "$tmp/author" && just help rigz 2>&1)" || true
chk="$(cd "$tmp/author" && justz check 2>&1)" && chk_rc=0 || chk_rc=$?
if [[ "$out" == *"my-overlay"*"check "*"status "*"The commands of rigz itself"*" tool "* && "$out" != *"Available recipes"* \
    && "$(grep -c 'my-overlay' <<<"$out")" -eq 1 && "$ran" == *"one"* && "$own" == *"doctor "*"overlay "* \
    && "$grp" == *"Usage: just tool <command>"* && "$one" == *"rigz tool git"* && "$alone" == *"check"* && "$alone" != *"doctor"* \
    && "$chk_rc" -eq 0 && "$chk" == "ok: "* ]]; then
    ok "9. the justfile for the author of an overlay shows one page with the commands of rigz, and runs them"
else
    bad "9. template" "$(head -n 6 <<<"$out") | ran=${ran:0:80} | grp=${grp:0:80} | one=${one:0:80} | alone=$alone | own=${own:0:80} | chk=$chk_rc ${chk:0:200}"
fi

# 10. The old name of rigz. "rigz migrate" leaves tz and tzh as plain scripts where justz is
# absent; with justz they become a shim of justz on files of rigz, as the name of an overlay is.
export RIGZ_SHIM_DIR="$JUSTZ_SHIM_DIR"
plain() {
    printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz "$@"\n' > "$JUSTZ_SHIM_DIR/tz"
    printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz help "$@"\n' > "$JUSTZ_SHIM_DIR/tzh"
    chmod +x "$JUSTZ_SHIM_DIR/tz" "$JUSTZ_SHIM_DIR/tzh"
}
plain
before="$("$RIGZ" overlay names -c 2>&1)" && before_rc=0 || before_rc=$?
out="$("$RIGZ" overlay names 2>&1)" && rc=0 || rc=$?
after="$("$RIGZ" overlay names -c 2>&1)" && after_rc=0 || after_rc=$?
if [[ "$before_rc" -eq 1 && "$before" == *"the old name of rigz is not in place"* && "$rc" -eq 0 && "$after_rc" -eq 0 && "$after" == *"the old name of rigz"* \
    && "$(jq -r '.tz' "$record")" == "" && ! -e "$JUSTZ_SHIM_DIR/tz.rigz-old" ]] && grep -q 'justz --as tz' "$JUSTZ_SHIM_DIR/tz" \
    && grep -q 'justz --as tzh' "$JUSTZ_SHIM_DIR/tzh" && [[ "$("$RIGZ" migrate -n 2>&1)" == *"Nothing of the old tool"* ]]; then
    ok "10. the plain scripts of the old name become a shim of justz, and a migration does not take it for a file of the old tool"
else
    bad "10. old name" "before=$before_rc rc=$rc after=$after_rc $out | $(cat "$record") | $(cat "$JUSTZ_SHIM_DIR/tz")"
fi

# 11. The old name then works as it did under the old tool: a bare command name finds its group,
# the page of a group has the name, a failure keeps the exit code of rigz and just adds no line.
bare="$(cd "$tmp" && tz git -h 2>&1)" || true
which="$(tz --which git 2>&1)" || true
page="$(tz tool 2>&1)" || true
fail="$(tz doctor no-such-module 2>&1)" && fail_rc=0 || fail_rc=$?
# The version and the help of the name are those of rigz, not those of justz.
ver="$(tz --version 2>&1)" || true
hlp="$(tz --help 2>&1)" || true
if [[ "$bare" == *"Usage: rigz tool git"* && "$which" == "tool git" && "$page" == *"Usage: tz tool <command>"* \
    && "$fail_rc" -eq 2 && "$fail" == *"is not a module"* && "$fail" != *"error: "* \
    && "$ver" == "$("$RIGZ" --version)" && "$hlp" == *"tz (rigz)"* ]]; then
    ok "11. the old name finds a bare command name, shows a group under its name, passes a failure of rigz on, and answers --version as rigz"
else
    bad "11. old name in use" "which=$which rc=$fail_rc ver=$ver | ${bare:0:120} | ${page:0:160} | $fail | ${hlp:0:120}"
fi

# 12. A name that another project of justz has stays its own, and the plain scripts stay too.
"$RIGZ" overlay names >/dev/null 2>&1 || true
justz shim remove tz >/dev/null 2>&1
rm -f "$record"
mkdir -p "$tmp/other"
printf '[doc("Say hi")]\nhi:\n    @echo hi\n' > "$tmp/other/justfile"
justz shim add "$tmp/other" --name tz --suffix h >/dev/null 2>&1
rm -f "$JUSTZ_SHIM_DIR/tz" "$JUSTZ_SHIM_DIR/tzh"
plain
out="$("$RIGZ" overlay names 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"belongs to another project of justz"* ]] && grep -q 'exec rigz "\$@"' "$JUSTZ_SHIM_DIR/tz" \
    && [[ "$(justz shim list --json | jq -r '.shims[] | select(.name == "tz") | .justfile')" -ef "$tmp/other/justfile" ]]; then
    ok "12. the old name of another project of justz is not taken, and the plain scripts stay"
else
    bad "12. old name taken" "rc=$rc $out"
fi

printf "names tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
