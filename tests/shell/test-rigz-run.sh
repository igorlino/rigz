#!/usr/bin/env bash
# Runs the rigz binary against this checkout: the Go tests use a fake exec, and this test proves
# that the real one starts a real script under bash 5 with RIGZ_ROOT and RIGZ_LIB set.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# shellcheck source=lib/registry.sh
source "$ROOT/lib/registry.sh"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# The binary of `just build`, or a fresh build. A machine with neither cannot run this test.
rigz="$ROOT/rigz"
if [[ ! -x "$rigz" ]]; then
    if ! command -v go >/dev/null 2>&1; then
        printf "  ⏭ rigz run tests (skipped, needs the rigz binary or Go)\n"
        exit 0
    fi
    rigz="$tmp/rigz"
    (cd "$ROOT" && go build -o "$rigz" ./cmd/rigz)
fi

# A root of its own, with one script that reports what it got.
root="$tmp/root"
mkdir -p "$root/modules/tool-probe" "$root/lib"
cat > "$root/modules/tool-probe/module.json" <<'JSON'
{"id": "tool-probe", "groups": {"tool": {"title": "Tools", "desc": "tools", "commands": {
  "probe": {"desc": "report the environment"},
  "other": {"desc": "the other system", "os": ["linux"]}}}}}
JSON
cat > "$root/modules/tool-probe/probe.sh" <<'PROBE'
#!/usr/bin/env bash
printf 'bash=%s\nroot=%s\nlib=%s\npwd=%s\nargs=%s\n' "${BASH_VERSINFO[0]}" "$RIGZ_ROOT" "$RIGZ_LIB" "$PWD" "$*"
exit "${PROBE_EXIT:-0}"
PROBE
: > "$root/modules/tool-probe/other.sh"

# 1. The script runs under bash 5, in the folder of the caller, with both paths and its arguments.
mkdir -p "$tmp/caller"
out="$(cd "$tmp/caller" && RIGZ_ROOT="$root" RIGZ_LIB=/stale "$rigz" tool probe -x 'two words' 2>&1)" && rc=0 || rc=$?
caller="$(cd "$tmp/caller" && pwd -P)"
real_root="$(cd "$root" && pwd -P)"
got_root="$(sed -n 's/^root=//p' <<<"$out")"
if [[ "$rc" -eq 0 && "$out" == *"bash=5"* && "$out" == *"args=-x two words"* && "$out" == *"lib=$got_root/lib"* ]] \
    && [[ "$(cd "$got_root" && pwd -P)" == "$real_root" && "$(cd "$(sed -n 's/^pwd=//p' <<<"$out")" && pwd -P)" == "$caller" ]]; then
    ok "1. rigz runs the script under bash 5 with RIGZ_ROOT, RIGZ_LIB, the arguments and the folder of the caller"
else
    bad "1. rigz tool probe" "rc=$rc $out"
fi

# 2. The exit code of the script is the exit code of rigz.
rc=0; RIGZ_ROOT="$root" PROBE_EXIT=3 "$rigz" tool probe >/dev/null 2>&1 || rc=$?
if [[ "$rc" -eq 3 ]]; then ok "2. the exit code of the script comes through"; else bad "2. exit code" "rc=$rc"; fi

# 3. With an old bash first on PATH, rigz still finds bash 5.
if [[ -x /bin/bash && "$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')" -lt 5 ]]; then
    out="$(RIGZ_ROOT="$root" PATH="/bin:/usr/bin" "$rigz" tool probe 2>&1)" && rc=0 || rc=$?
    if [[ "$rc" -eq 0 && "$out" == *"bash=5"* ]]; then ok "3. rigz finds bash 5 when PATH has only the old bash"; else bad "3. old bash first" "rc=$rc $out"; fi
else
    printf "  ⏭ 3. rigz finds bash 5 when PATH has only the old bash (skipped, needs macOS: /bin/bash is bash 5 here)\n"
fi

# 4. A command of the other system is wrong usage, exit 2, and nothing runs.
out="$(RIGZ_ROOT="$root" RIGZ_PLATFORM_OS=macos "$rigz" tool other 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 2 && "$out" == *"runs on linux only"* ]]; then ok "4. a command of the other system exits 2 and names its system"; else bad "4. other system" "rc=$rc $out"; fi

# 5. Without RIGZ_ROOT, rigz runs the modules that the binary holds: it unpacks them below the
# state directory, and a file that somebody changed there is restored before the next run.
state="$tmp/state"
out="$(cd "$tmp/caller" && env -u RIGZ_ROOT -u RIGZ_LIB XDG_STATE_HOME="$state" "$rigz" tool tlrc -h 2>&1)" && rc=0 || rc=$?
unpacked=("$state"/rigz/root/*/)
script="${unpacked[0]}modules/tool-tlrc/tlrc.sh"
if [[ "$rc" -eq 0 && "$out" == *[Uu]sage* && "$out" != *checkout* && ${#unpacked[@]} -eq 1 && -x "$script" && ! -x "${unpacked[0]}lib/common.sh" ]]; then
    ok "5. no RIGZ_ROOT: rigz unpacks its own modules below the state directory and runs them"
else
    bad "5. modules of the binary" "rc=$rc $out"
fi
printf 'echo changed-by-someone\n' >> "$script"
out="$(env -u RIGZ_ROOT -u RIGZ_LIB XDG_STATE_HOME="$state" "$rigz" tool tlrc -h 2>&1)" && rc=0 || rc=$?
kept=("$state"/rigz/changed/*/modules/tool-tlrc/tlrc.sh)
if [[ "$rc" -eq 0 && "$out" == *"modules/tool-tlrc/tlrc.sh was changed and is restored"* && "$out" != *changed-by-someone* ]] \
    && ! grep -q changed-by-someone "$script" && grep -q changed-by-someone "${kept[0]}"; then
    ok "5b. a changed file of the unpacked modules is restored before the run, reported, and kept as a copy"
else
    bad "5b. changed file" "rc=$rc $out"
fi
# A checkout is not checked against the binary, so a run from one says so.
out="$(RIGZ_ROOT="$root" "$rigz" tool probe 2>&1 >/dev/null)" || true
if [[ "$out" == *"running the modules of the checkout"*"(RIGZ_ROOT)"* ]]; then ok "5c. a run from a checkout names the checkout"; else bad "5c. checkout notice" "$out"; fi

# 6. Every command of this checkout answers -h through rigz. This is the first check that runs
# each merged script as a command.
broken=""
wsl=0
# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if platform_is_linux; then wsl=1; fi
while IFS=$'\t' read -r group cmd; do
    if [[ "$group" == core ]]; then args=("$cmd"); else args=("$group" "$cmd"); fi
    # The state of rigz stays in the folder of the test, also for a command that writes help files.
    # The machine has a desktop and, on Linux, a Windows host: every command is then allowed, and
    # -h runs each script. A runner and a container have neither.
    rc=0; out="$(RIGZ_ROOT="$ROOT" RIGZ_PLATFORM_DESKTOP=1 RIGZ_PLATFORM_WSL="$wsl" XDG_STATE_HOME="$state" XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache" "$rigz" "${args[@]}" -h 2>&1 </dev/null)" || rc=$?
    # A command of the other system exits 2 and says where it runs.
    [[ "$rc" -eq 2 && "$out" == *"only, and this system is"* ]] && continue
    if [[ "$rc" -ne 0 ]] || [[ "$out" != *[Uu]sage* ]]; then
        broken+="    ${args[*]}: rc=$rc $(head -n 2 <<<"$out" | tr '\n' ' ')"$'\n'
    fi
done < <(registry_json | jq -r '.groups | to_entries[] | .key as $g | .value.commands | keys[] | [$g, .] | @tsv')
if [[ -z "$broken" ]]; then ok "6. every command of the registry answers -h through rigz"; else bad "6. commands that do not answer -h" "$broken"; fi

# 7. rigz help starts justz in a folder with files that rigz made from the manifests. A stand-in
# for justz reports where it started; just then runs a recipe of those files, and the real justz,
# where the machine has one, finds the recipes and the registry in step.
mkdir -p "$tmp/justz-bin"
printf '#!/bin/sh\npwd\nprintf "%%s\\n" "$*"\n' > "$tmp/justz-bin/justz"
chmod +x "$tmp/justz-bin/justz"
out="$(RIGZ_ROOT="$ROOT" XDG_STATE_HOME="$state" PATH="$tmp/justz-bin:$PATH" "$rigz" help sec fleet 2>/dev/null)" && rc=0 || rc=$?
gen_dir="$(head -n 1 <<<"$out")"
if [[ "$rc" -eq 0 && "$(tail -n 1 <<<"$out")" == "help sec fleet" && "$gen_dir" == */rigz/gen/* && -f "$gen_dir/justfile" && -f "$gen_dir/just/sec.just" ]] \
    && jq -e '.cli == "rigz" and (.groups.sec.commands.fleet.desc | length > 0)' "$gen_dir/config/commands.json" >/dev/null; then
    ok "7. rigz help starts justz in a folder with a justfile, the group files and one registry"
else
    bad "7. generated files" "rc=$rc $out"
fi
if command -v just >/dev/null 2>&1; then
    out="$(cd "$tmp/caller" && env -u RIGZ_ROOT -u RIGZ_LIB just --justfile "$gen_dir/justfile" sec fleet -h 2>&1)" && rc=0 || rc=$?
    list="$(just --justfile "$gen_dir/justfile" --list 2>&1)" || true
    if [[ "$rc" -eq 0 && "$out" == *[Uu]sage* && "$list" == *"doctor"* && "$list" == *"tool ..."* ]]; then
        ok "7b. just runs a command through the generated files, with no variable set by the caller"
    else
        bad "7b. just on the generated files" "rc=$rc $out / $list"
    fi
    # A command that the binary runs itself: its recipe starts rigz with the group and the command.
    out="$(cd "$tmp/caller" && env -u RIGZ_ROOT -u RIGZ_LIB PATH="$(dirname "$rigz"):$PATH" XDG_STATE_HOME="$state" XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache" \
        just --justfile "$gen_dir/justfile" apps validate 2>&1)" && rc=0 || rc=$?
    if [[ "$rc" -eq 0 && "$out" == *"apps."*".json valid ("* ]]; then
        ok "7b2. just runs a command of the binary through the generated files"
    else
        bad "7b2. just on a command of the binary" "rc=$rc $out"
    fi
else
    printf "  ⏭ 7b. just runs a command through the generated files (skipped, needs just)\n"
fi
if command -v justz >/dev/null 2>&1; then
    out="$(cd "$gen_dir" && justz check 2>&1)" || true
    if [[ "$out" == *"justz check: 0 errors"* ]]; then
        ok "7c. justz finds no error in the generated files: every recipe has its entry and the same text"
    else
        bad "7c. justz check on the generated files" "$(grep -E 'error|justz check:' <<<"$out" | head -n 8)"
    fi
else
    printf "  ⏭ 7c. justz check on the generated files (skipped, needs justz)\n"
fi

printf "rigz run tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
