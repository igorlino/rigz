#!/usr/bin/env bash
# Tests for lib/engine.sh: the result of a hook, a module that one path needs, and the one call
# that runs a command as root.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Each case runs in a new shell without the variables that the library reads.
run() {
    env -u RIGZ_RESULT -u RIGZ_MODULES -u RIGZ_BIN "$@" bash -c 'set -euo pipefail; source "$0/lib/engine.sh"; eval "$1"' "$ROOT" "$CODE" 2>&1
}

echo "engine.sh"
CODE="$(cat <<'CASE'
hook_note "s-claude"; hook_note 'a "quoted" one'; hook_result changed $'two shims\nand a tab\there \\ end' "rigz setup x"
CASE
)"
out="$(run env RIGZ_RESULT="$tmp/r1.json")" && rc=0 || rc=$?
want='{"schema":1,"status":"changed","message":"two shims\nand a tab\there \\ end","fix":"rigz setup x","details":["s-claude","a \"quoted\" one"]}'
if [[ "$rc" -eq 0 && -z "$out" && "$(cat "$tmp/r1.json")" == "$want" ]]; then ok "1. hook_result writes one JSON document with the details"; else bad "1. report" "rc=$rc out=$out file=$(cat "$tmp/r1.json" 2>/dev/null)"; fi
if jq -e '.message | test("two shims\nand a tab\there")' "$tmp/r1.json" >/dev/null; then ok "2. jq reads the report, with the line break and the tab"; else bad "2. report is not valid JSON" "$(cat "$tmp/r1.json")"; fi

CODE='hook_result ok first; hook_result failed second "fix it"'
run env RIGZ_RESULT="$tmp/r3.json" >/dev/null
if [[ "$(jq -r '.status + "|" + .message + "|" + .fix' "$tmp/r3.json")" == "failed|second|fix it" ]]; then ok "3. the last call wins"; else bad "3. last call" "$(cat "$tmp/r3.json")"; fi

CODE='hook_result great "x"'
out="$(run env RIGZ_RESULT="$tmp/r4.json")" && rc=0 || rc=$?
if [[ "$rc" -eq 2 && "$out" == *"unknown status 'great'"* && ! -s "$tmp/r4.json" ]]; then ok "4. an unknown status is refused and writes nothing"; else bad "4. unknown status" "rc=$rc $out"; fi

CODE='hook_result needs-person "sign in" "op signin"'
out="$(run env)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == "needs-person: sign in (fix: op signin)" ]]; then ok "5. run by hand, without the engine, the result is printed"; else bad "5. no RIGZ_RESULT" "rc=$rc $out"; fi

codes=""
for word in ok changed failed needs-person needs-restart; do
    CODE="hook_exit $word m; echo not-reached"
    out="$(run env RIGZ_RESULT="$tmp/r6.json")" && rc=0 || rc=$?
    codes+="$word=$rc$out "
done
if [[ "$codes" == "ok=0 changed=0 failed=1 needs-person=3 needs-restart=5 " ]]; then ok "6. hook_exit ends the hook with the exit code of its status"; else bad "6. hook_exit" "$codes"; fi

CODE='require_module sbx; echo ran'
out="$(run env RIGZ_MODULES="core sbx tool-git")" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == ran ]]; then ok "7. require_module passes for an enabled module"; else bad "7. enabled" "rc=$rc $out"; fi
out="$(run env RIGZ_MODULES="core sbx-extra tool-git")" && rc=0 || rc=$?
if [[ "$rc" -eq 4 && "$out" == *"needs the module sbx"*"rigz module enable sbx"* && "$out" != *ran* ]]; then ok "8. require_module exits 4 and names the command that enables the module"; else bad "8. not enabled" "rc=$rc $out"; fi
out="$(run env)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == ran ]]; then ok "9. a script that is run by hand takes each module as enabled"; else bad "9. no list" "rc=$rc $out"; fi
CODE='module_enabled sbx && echo yes || echo no'
out="$(run env RIGZ_MODULES="")"
if [[ "$out" == no ]]; then ok "10. an empty list has no module"; else bad "10. empty list" "$out"; fi

cat >"$tmp/rigz" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$#" "$@"
exit 6
FAKE
chmod +x "$tmp/rigz"
CODE='run_elevated apt-get install -y "a b" || echo "rc=$?"'
out="$(run env RIGZ_BIN="$tmp/rigz")"
if [[ "$out" == $'7\nstep\n--elevated\n--\napt-get\ninstall\n-y\na b\nrc=6' ]]; then ok "11. run_elevated passes the command to rigz step as a list, and returns its exit code"; else bad "11. run_elevated" "$out"; fi
CODE='run_elevated true'
out="$(run env)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"run this command through rigz"* ]]; then ok "12. run_elevated needs rigz"; else bad "12. no RIGZ_BIN" "rc=$rc $out"; fi

# A hook that "set -e" ends says where. died <case> <lines of the hook>: run it as rigz does.
mkdir -p "$tmp/mod/hooks"
died() {
    rm -f "$tmp/died.json"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nsource "$RIGZ_LIB/engine.sh"\n%s\n' "$1" >"$tmp/mod/hooks/update.sh"
    env RIGZ_RESULT="$tmp/died.json" RIGZ_HOOK=update RIGZ_MODULE_DIR="$tmp/mod" bash "$tmp/mod/hooks/update.sh" >/dev/null 2>&1 && rc=0 || rc=$?
    if [[ -s "$tmp/died.json" ]]; then said="$(jq -r '.status + "|" + .message' "$tmp/died.json")"; else said=""; fi
}
died $'list() { false | cat; }\nmain() {\n    local x\n    x="$(list)"\n    echo not-reached\n}\nmain'
if [[ "$rc" -eq 1 && "$said" == 'failed|stopped at hooks/update.sh:7 (exit 1): x="$(list)"' ]]; then ok "13. a hook that dies inside a function names the file, the line and the command"; else bad "13. died" "rc=$rc $said"; fi
died $'secret=hunter2\ngrep -q "$secret" /dev/null'
if [[ "$rc" -eq 1 && "$said" == *'grep -q "$secret" /dev/null' && "$said" != *hunter2* ]]; then ok "14. the command is the text of the script, without the value of a variable"; else bad "14. value" "rc=$rc $said"; fi
died $'false || true\nif false; then :; fi\nx="$(false; echo kept)"\n(exit 4) || true\nexit 1'
if [[ "$rc" -eq 1 && -z "$said" ]]; then ok "15. a failure that the hook handled is not reported, and a plain exit says nothing"; else bad "15. handled" "rc=$rc $said"; fi
died 'bash -c "exit 3"'
if [[ "$rc" -eq 3 && -z "$said" ]]; then ok "16. exit 3 of a last command still means needs-person"; else bad "16. exit 3" "rc=$rc $said"; fi
died $'hook_result needs-person "sign in"\nfalse'
if [[ "$said" == "needs-person|sign in" ]]; then ok "17. a result that the hook reported stays"; else bad "17. reported" "rc=$rc $said"; fi
died 'echo a | grep b | cat'
if [[ "$rc" -eq 1 && "$said" == "failed|stopped at hooks/update.sh:4 (exit 1): a pipeline on this line" ]]; then ok "19. a pipeline is named as one, not by a part that did not fail"; else bad "19. pipeline" "rc=$rc $said"; fi
printf 'set -euo pipefail\nsource "$RIGZ_LIB/engine.sh"\nfalse\n' >"$tmp/mod/child.sh"
died $'bash "$RIGZ_MODULE_DIR/child.sh" || true\nexit 1'
if [[ "$rc" -eq 1 && -z "$said" ]]; then ok "18. a script that the hook starts reports nothing for it"; else bad "18. child" "rc=$rc $said"; fi

printf "engine tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
