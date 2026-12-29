#!/usr/bin/env bash
# Runs the rigz binary with an overlay: a folder of modules that is not part of rigz. The Go
# tests cover the approval and the rules of loading; this test proves that a real script of an
# overlay module runs with the paths of the contract, and that the helpers of lib/engine.sh find
# the folders and the extension points.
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

# An overlay with one module: a command, a check hook, the file of an extension point and an
# app for the catalog of each system.
ov="$tmp/overlay"
mod="$ov/modules/corp-hello"
mkdir -p "$mod/hooks" "$mod/ext" "$mod/data" "$mod/lib"
cat > "$mod/module.json" <<'JSON'
{"id": "corp-hello", "extends": ["sec.fleet-host"], "uses": ["apps"],
 "groups": {"corp": {"title": "Corporate", "desc": "Commands of the test overlay",
   "commands": {"hello": {"desc": "Say hello", "args": [{"name": "-h, --help", "desc": "Print the help"}]}}}}}
JSON
cat > "$mod/hello.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "Usage: rigz corp hello"
    exit 0
fi
echo "id=$RIGZ_MODULE_ID source=$RIGZ_MODULE_SOURCE"
echo "own=$(module_dir corp-hello) dir=$RIGZ_MODULE_DIR"
echo "apps=$(module_dir apps)"
echo "none=$(module_dir no-such-module || echo missing)"
echo "ext=$(extension_files sec.fleet-host)"
echo "other=$(extension_files sbx.kit | wc -l | tr -d ' ')"
if extension_source sec.fleet-host; then fleet_host_name; fi
SCRIPT
cat > "$mod/hooks/check.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
echo "the check of corp-hello ran"
SCRIPT
cat > "$mod/ext/sec.fleet-host.sh" <<'SCRIPT'
# shellcheck shell=bash
fleet_host_name() { echo "host=example"; }
SCRIPT
chmod +x "$mod/hello.sh" "$mod/hooks/check.sh"
for system in macos linux; do
    source=cask package=demo-notes bundle=DemoNotes.app
    [[ "$system" == linux ]] && source=winget package=Demo.Notes bundle=DemoNotes.exe
    jq -n --arg s "$source" --arg p "$package" --arg b "$bundle" '{apps: [{key: "demo-notes", source: $s, package: $p,
        bundle: $b, category: "utility", recommended: false, description: "Notes of the test overlay"}]}' \
        > "$mod/data/apps.$system.json"
done

# The overlay of an author: rigz reads the folder itself. The list is the file that
# 'rigz overlay add --dev' writes after a person said yes at a terminal.
mkdir -p "$XDG_CONFIG_HOME/rigz"
jq -n --arg p "$ov" '{schema: 1, overlays: [{name: "corp", path: $p, origin: $p, dev: true, approved: {}}]}' \
    > "$XDG_CONFIG_HOME/rigz/overlays.json"

# 1. The command of the overlay runs, with the variables of the contract.
out="$("$RIGZ" corp hello 2>/dev/null)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"id=corp-hello source=corp"* && "$out" == *"own=$mod dir=$mod"* \
    && "$out" == *"apps=$ROOT/modules/apps"* && "$out" == *"none=missing"* \
    && "$out" == *"ext=$mod/ext/sec.fleet-host.sh"* && "$out" == *"other=0"* && "$out" == *"host=example"* ]]; then
    ok "1. a command of an overlay runs with its paths, and finds the modules and the extension point"
else
    bad "1. command of an overlay" "rc=$rc $out"
fi

# 2. The lists name the overlay, its module and the point that it claims.
list="$("$RIGZ" overlay list 2>/dev/null)"
modules="$("$RIGZ" module list 2>/dev/null)"
groups="$("$RIGZ" --help 2>/dev/null)"
if [[ "$list" == *"corp"*"folder of its author"*"corp-hello"* && "$modules" == *"corp-hello"*"[overlay corp]"*"[extends sec.fleet-host]"* \
    && "$groups" == *"corp"*"Corporate"* ]]; then
    ok "2. overlay list, module list and the usage name the overlay and its module"
else
    bad "2. lists" "$list | $(grep corp <<<"$modules") | $(grep -i corp <<<"$groups")"
fi

# 3. rigz doctor runs the check hook of the overlay module.
out="$("$RIGZ" doctor corp-hello -v 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"corp-hello"*"ok"* && "$out" == *"its content is not checked"* ]]; then
    ok "3. rigz doctor runs the hook of an overlay module and names the folder of an author"
else
    bad "3. doctor" "rc=$rc $out"
fi

# 4. The catalog has the app of the overlay, and the Brewfile of rigz does not.
out="$("$RIGZ" apps list -j 2>/dev/null)" && rc=0 || rc=$?
valid="$("$RIGZ" apps validate 2>&1)" && vrc=0 || vrc=$?
if [[ "$rc" -eq 0 && "$(jq -r '[.apps[] | select(.key == "demo-notes")] | length' <<<"$out")" == "1" && "$vrc" -eq 0 ]]; then
    ok "4. an overlay adds an app to the catalog, and the catalog of rigz stays valid"
else
    bad "4. app of an overlay" "rc=$rc $out | vrc=$vrc $valid"
fi

# 5. rigz module check passes the module, and names what is wrong with a broken one.
out="$("$RIGZ" module check "$ov" 2>&1)" && rc=0 || rc=$?
cp -R "$ov" "$tmp/broken"
chmod -x "$tmp/broken/modules/corp-hello/hello.sh"
echo '#!/usr/bin/env bash' > "$tmp/broken/modules/corp-hello/stray.sh"
broken="$("$RIGZ" module check "$tmp/broken" 2>&1)" && brc=0 || brc=$?
if [[ "$rc" -eq 0 && "$out" == *"1 module(s) in order"* && "$brc" -eq 1 \
    && "$broken" == *"hello.sh is not executable"* && "$broken" == *"stray.sh is the script of no command"* ]]; then
    ok "5. module check passes a module in order and names the faults of a broken one"
else
    bad "5. module check" "rc=$rc $out | brc=$brc $broken"
fi

# 6. A module with a fault is left out with the reason, and the rest of rigz keeps working.
mkdir -p "$ov/modules/corp-clash"
echo '{"id": "corp-clash", "groups": {"apps": {"commands": {"list": {"desc": "mine"}}}}}' > "$ov/modules/corp-clash/module.json"
modules="$("$RIGZ" module list 2>/dev/null)"
out="$("$RIGZ" apps list 2>/dev/null)" && rc=0 || rc=$?
hello="$("$RIGZ" corp hello 2>/dev/null)" && hrc=0 || hrc=$?
if [[ "$modules" == *"corp-clash"*"disabled:"*"is in two modules: apps and corp-clash"* && "$rc" -eq 0 && "$out" == *"demo-notes"* \
    && "$hrc" -eq 0 && "$hello" == *"id=corp-hello"* ]]; then
    ok "6. an overlay module that wants a command of rigz is disabled, and nothing else changes"
else
    bad "6. module with a fault" "$(grep clash <<<"$modules") | rc=$rc hrc=$hrc"
fi
rm -rf "$ov/modules/corp-clash"

# 7. Without a terminal nobody can approve an overlay: add exits 3 and registers nothing.
before="$(cat "$XDG_CONFIG_HOME/rigz/overlays.json")"
out="$("$RIGZ" overlay add "$ov" --name second </dev/null 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 3 && "$out" == *"corp-hello:check"* && "$out" == *"Nobody can answer here"* \
    && "$(cat "$XDG_CONFIG_HOME/rigz/overlays.json")" == "$before" && ! -e "$XDG_CONFIG_HOME/rigz/overlays/second" ]]; then
    ok "7. overlay add shows what the overlay brings, and without a terminal registers nothing"
else
    bad "7. overlay add without a terminal" "rc=$rc $out"
fi

# 8. The helpers work for a script that is run by hand, without rigz.
out="$(env -u RIGZ_MODULE_PATHS -u RIGZ_EXTENSIONS bash -c 'source "$RIGZ_LIB/engine.sh"; module_dir apps; extension_files sbx.kit; extension_source sbx.kit || echo "no owner"')"
if [[ "$out" == "$ROOT/modules/apps"$'\n'"no owner" ]]; then
    ok "8. without rigz, module_dir gives the module of the checkout and no point has an owner"
else
    bad "8. helpers without rigz" "$out"
fi

printf "overlay tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
