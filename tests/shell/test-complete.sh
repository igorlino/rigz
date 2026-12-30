#!/usr/bin/env bash
# shellcheck disable=SC2015  # "cond && ok || bad": ok always succeeds
# The completion of rigz, through the real binary: "rigz __complete" answers what can come next,
# and "rigz shell init zsh" gives zsh the function that asks it.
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
export HOME="$tmp/home" RIGZ_SHIM_DIR="$tmp/shims"
mkdir -p "$HOME" "$RIGZ_SHIM_DIR" "$tmp/bin"
ln -s "$RIGZ" "$tmp/bin/rigz"
export PATH="$tmp/bin:$PATH"

# 1. The commands of the binary itself are always there, also without justz, and once.
out="$("$RIGZ" __complete -- ov 2>&1)" && rc=0 || rc=$?
[[ "$(grep -c '^overlay' <<<"$out")" == 1 ]] || rc=9
none="$("$RIGZ" __complete -- tool git ov 2>&1)" || true
if [[ "$rc" -eq 0 && "$out" == overlay$'\t'* && "$none" != *overlay* ]]; then
    ok "1. the first word completes to a command of the binary, and a later word does not"
else
    bad "1. own commands" "rc=$rc $out | $none"
fi

# 2. The groups, commands and flags are those of the modules. This needs justz.
if command -v justz >/dev/null 2>&1 && command -v just >/dev/null 2>&1; then
    groups="$("$RIGZ" __complete -- '' 2>&1 | cut -f1 | paste -sd' ' -)"
    cmds="$("$RIGZ" __complete -- tool g 2>&1 | cut -f1 | paste -sd' ' -)"
    flags="$("$RIGZ" __complete -- tool git - 2>&1 | cut -f1 | paste -sd' ' -)"
    help="$("$RIGZ" __complete -- help tool gi 2>&1 | cut -f1 | paste -sd' ' -)"
    old="$("$RIGZ" __complete --help -- to 2>&1 | cut -f1 | paste -sd' ' -)"
    if [[ " $groups " == *" overlay "* && " $groups " == *" tool "* && " $groups " == *" doctor "* && " $cmds " == *" git "* && " $flags " == *" --check "* \
        && "$help" == git && "$old" == tool ]]; then
        ok "2. the groups, the commands of a group, the flags of a command, and the words after help"
    else
        bad "2. modules" "groups=$groups | cmds=$cmds | flags=${flags:0:120} | help=$help | old=$old"
    fi
    # 2b. The first word is one that rigz runs: a group or a command of the core, and not the
    # name of a command without its group. The commands of the binary have their words, and
    # doctor takes a module.
    first="$("$RIGZ" __complete -- a 2>&1 | cut -f1 | paste -sd' ' -)"
    ov="$("$RIGZ" __complete -- overlay '' 2>&1 | cut -f1 | paste -sd' ' -)"
    mod="$("$RIGZ" __complete -- module disable tool-g 2>&1 | cut -f1 | paste -sd' ' -)"
    doc="$("$RIGZ" __complete -- doctor tool-z 2>&1 | cut -f1 | paste -sd' ' -)"
    dflag="$("$RIGZ" __complete -- doctor - 2>&1 | cut -f1 | paste -sd' ' -)"
    add="$("$RIGZ" __complete -- overlay add '' 2>&1)"
    if [[ "$first" == "ai apps" && "$ov" == "add list update remove names" && " $mod " == *" tool-git "* && "$doc" == tool-zoxide \
        && " $dflag " == *" --fix "* && " $dflag " != *" tool-"* && "$add" == ":files" ]]; then
        ok "2b. the first word is one that rigz runs; overlay, module and doctor complete their words"
    else
        bad "2b. binary" "first=$first | ov=$ov | mod=$mod | doc=$doc | dflag=${dflag:0:80} | add=$add"
    fi
else
    echo "  ⏭ 2. the groups, commands and flags of the modules (skipped, needs just and justz)"
fi

# 3. A broken state prints nothing: a completion never fills the terminal with an error.
out="$(XDG_CONFIG_HOME="$tmp/file" "$RIGZ" __complete -- tool 2>/dev/null)" && rc=0 || rc=$?
: > "$tmp/file"
both="$(XDG_STATE_HOME="$tmp/file/x" "$RIGZ" __complete -- tool g 2>&1)" && rc2=0 || rc2=$?
[[ "$rc" -eq 0 && "$rc2" -eq 0 && "$both" != *"rigz:"* ]] && ok "3. an error is no output: the completion stays silent" || bad "3. silence" "rc=$rc rc2=$rc2 $both"

# 4. zsh gets the function for rigz, and for an old name only when the file is a shim of rigz.
comp="$XDG_STATE_HOME/rigz/completion/rigz.zsh"
init="$("$RIGZ" shell init zsh 2>/dev/null)"
first="$(grep compdef "$comp" | tail -n 1)"
printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz "$@"\n' > "$RIGZ_SHIM_DIR/tz"
printf '#!/bin/sh\necho mine\n' > "$RIGZ_SHIM_DIR/tzh"
"$RIGZ" shell init zsh >/dev/null 2>&1
with="$(grep compdef "$comp" | tail -n 1)"
if [[ "$first" == "  compdef _rigz_complete rigz" && "$with" == "  compdef _rigz_complete rigz tz" \
    && "$init" == *'(( $+functions[compdef] )) && source '*"completion/rigz.zsh"* ]]; then
    ok "4. rigz shell init zsh sources the completion for rigz, and for tz when it is a shim of rigz"
else
    bad "4. shell init" "$first | $with | $(tail -n 2 <<<"$init")"
fi

# 5. A real zsh takes the code, when the machine has one.
if command -v zsh >/dev/null 2>&1; then
    got="$(zsh -f -c 'autoload -Uz compinit; compinit -u -d "$1"; eval "$(rigz shell init zsh)"; print -r -- "$_comps[rigz] $_comps[tz]"' zsh "$tmp/zcompdump" 2>&1)" || true
    plain="$(zsh -f -c 'eval "$(rigz shell init zsh)"; print -r -- "started ${+functions[_rigz_complete]}"' 2>&1)" || true
    [[ "$got" == "_rigz_complete _rigz_complete" && "$plain" == "started 0" ]] && ok "5. zsh with compinit has the completion, and zsh without it starts without an error" \
        || bad "5. zsh" "$got | $plain"
else
    echo "  ⏭ 5. a real zsh takes the code (skipped, needs zsh)"
fi

# 6. bash gets the completion and nothing else, for the same names.
comp_bash="$XDG_STATE_HOME/rigz/completion/rigz.bash"
init="$("$RIGZ" shell init bash 2>/dev/null)" && rc=0 || rc=$?
flag="$("$RIGZ" shell init bash --time 2>&1)" && flag_rc=0 || flag_rc=$?
if [[ "$rc" -eq 0 && "$init" == *"source '$comp_bash'"* && "$init" != *compdef* && "$init" != *init.zsh* \
    && "$(tail -n 1 "$comp_bash")" == "complete -F _rigz_complete rigz tz" && "$flag_rc" -eq 2 && "$flag" == *"bash gets the completion only"* ]]; then
    ok "6. rigz shell init bash sources the completion for rigz and tz, and no code for zsh"
else
    bad "6. shell init bash" "rc=$rc flag=$flag_rc $init | $(tail -n 1 "$comp_bash" 2>&1)"
fi

# 7. A real bash takes the code and completes with it: this bash, and the bash 3.2 of macOS.
try_bash='eval "$(rigz shell init bash)"
COMP_WORDS=(rigz ov); COMP_CWORD=1; _rigz_complete; first="${COMPREPLY[*]}"
COMP_WORDS=(rigz overlay na); COMP_CWORD=2; _rigz_complete
printf "%s|%s|%s" "$first" "${COMPREPLY[*]}" "$(complete -p rigz)"'
for shell in "$BASH" /bin/bash; do
    [[ -x "$shell" ]] || continue
    got="$("$shell" --norc --noprofile -c "$try_bash" 2>&1)" || true
    [[ "$got" == "overlay|names|complete -F _rigz_complete rigz" ]] && ok "7. $shell completes a command and a word of a command of the binary" || bad "7. $shell" "$got"
done

printf "completion tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
