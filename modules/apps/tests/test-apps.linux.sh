#!/usr/bin/env bash
# Unit tests for the modules/apps/data/apps.linux.json catalog tooling: winget install/check/uninstall, hooks, bundle -g, validate.
# Install/list/check basics live in test-tool-and-apps.sh.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_linux; then
    printf "  ⏭ apps tests, Linux part (skipped, needs Linux)\n"
    exit 0
fi
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp_home="$(mktemp -d)"
trap 'rm -rf "$tmp_home"' EXIT
# The apps group is run by the binary; its state goes to the folder of this test.
# shellcheck source=tests/shell/rigz-bin.sh
source "$ROOT/tests/shell/rigz-bin.sh"
rigz_test_bin "$tmp_home"

app_count="$(jq length "$ROOT/modules/apps/data/apps.linux.json")"
fake_apps="$tmp_home/Applications"
mkdir -p "$fake_apps"

# 1-4. winget.exe install, idempotence, check, and vscode-remote-wsl hook
shim_bin="$tmp_home/shim-bin"; winget_log="$tmp_home/winget-log"
mkdir -p "$shim_bin"
cat > "$shim_bin/winget.exe" <<'WSHIM'
#!/usr/bin/env bash
if [[ "$1" == "install" ]]; then
    [[ -n "${WINGET_FAIL:-}" ]] && exit 1
    [[ -n "${WINGET_NOOP:-}" ]] && exit 0
    echo "$*" >> "$WINGET_LOG"
    touch "$APPLICATIONS_DIR/Code.exe"
    exit 0
fi
if [[ "$1" == "uninstall" ]]; then
    rm -f "$APPLICATIONS_DIR/peazip.exe"
    exit 0
fi
exit 1
WSHIM
chmod +x "$shim_bin/winget.exe"
cat > "$shim_bin/code" <<'CSHIM'
#!/usr/bin/env bash
if [[ "$1" == "--list-extensions" ]]; then
    echo "ms-vscode-remote.remote-wsl"
    exit 0
fi
exit 0
CSHIM
chmod +x "$shim_bin/code"

# VSCODE_BIN keeps the Remote-WSL hook on the stub instead of the real Windows host's extensions.json.
run_vscode_app() { PATH="$shim_bin:$PATH" WINGET_LOG="$winget_log" APPLICATIONS_DIR="$fake_apps" VSCODE_BIN="$shim_bin/code" "$@"; }
out="$(run_vscode_app "$RIGZ" apps install -k vscode 2>&1)"
if [[ "$out" == *"Installed vscode"* && "$out" == *"Ensured VS Code Remote-WSL extension"* && "$(cat "$winget_log")" == *"Microsoft.VisualStudioCode"* ]]; then ok "1. install -k vscode runs winget.exe install and vscode-remote-wsl hook"; else bad "1. winget install + hook" "$out"; fi
out="$(run_vscode_app "$RIGZ" apps install -k vscode 2>&1)"
if [[ "$out" == *"already installed (Code.exe)"* && "$(wc -l < "$winget_log" | tr -d ' ')" == "1" ]]; then ok "2. second install is idempotent and does not call winget.exe install again"; else bad "2. idempotent install" "$out"; fi
out="$(run_vscode_app "$RIGZ" apps check -k vscode 2>&1)"
if [[ "$out" == *"vscode"* && "$out" == *"Remote-WSL extension installed"* ]]; then ok "3. check -k vscode reports installed status and Remote-WSL hook"; else bad "3. check vscode" "$out"; fi
rm -f "$fake_apps/Code.exe"
out="$(WINGET_FAIL=1 run_vscode_app "$RIGZ" apps install -k vscode 2>&1 || true)"
if [[ "$out" == *"Failed to install vscode"* ]]; then ok "4. winget.exe install failure is reported"; else bad "4. winget failure" "$out"; fi

# 5-7. uninstall previews per winget source and refuses to remove everything
out="$("$RIGZ" apps uninstall 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 2 && "$out" == *"needs -k <app>, -C <category>, -s <source>, or -r"* ]]; then ok "5. uninstall without -k/-C is refused with exit 2"; else bad "5. uninstall guard" "rc=$rc $out"; fi
touch "$fake_apps/wt.exe" "$fake_apps/PowerToys.exe" "$fake_apps/peazip.exe"
out="$(APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps uninstall -k windows-terminal -n 2>&1)"
out2="$(APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps uninstall -k powertoys -n 2>&1)"
if [[ "$out" == *"winget.exe uninstall --exact --id Microsoft.WindowsTerminal"* && "$out2" == *"winget.exe uninstall --exact --id Microsoft.PowerToys"* ]]; then ok "6. uninstall -n previews winget.exe removal"; else bad "6. uninstall dry-run" "$out | $out2"; fi

out="$(HOME="$tmp_home" PATH="$shim_bin:$PATH" APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps uninstall -k peazip 2>&1)"
if [[ ! -f "$fake_apps/peazip.exe" && "$out" == *"Uninstalled peazip"* ]]; then ok "7. uninstall -k peazip runs winget.exe uninstall and removes app"; else bad "7. peazip uninstall" "$out"; fi

# 8. bundle -g regenerates the curated-apps block of a drifted Brewfile
cp "$ROOT/modules/apps/data/Brewfile.linux" "$tmp_home/Brewfile"
sed -i.bak '/^# winget "Microsoft\.WindowsTerminal"/d' "$tmp_home/Brewfile" && rm -f "$tmp_home/Brewfile.bak"
out="$(BREWFILE_PATH="$tmp_home/Brewfile" "$RIGZ" apps bundle -g 2>&1)"
if cmp -s "$tmp_home/Brewfile" "$ROOT/modules/apps/data/Brewfile.linux" && [[ "$out" == *"Regenerated"* ]]; then ok "8. bundle -g restores the generated Brewfile block"; else bad "8. bundle -g" "$out"; fi

# 9-11. validate passes on the repo catalog and rejects a broken one
out="$("$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"valid ($app_count apps)"* ]]; then ok "9. validate passes on modules/apps/data/apps.linux.json"; else bad "9. validate" "rc=$rc $out"; fi
jq '. + [.[0] | .category = "utilty"] | .[1].source = "pip" | .[2].hooks = {install: "nope"}' "$ROOT/modules/apps/data/apps.linux.json" > "$tmp_home/bad.json"
out="$(APPS_JSON_PATH="$tmp_home/bad.json" "$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"duplicate key: 1password"* && "$out" == *"unknown source pip"* ]]; then ok "10. validate reports duplicate keys and unknown sources"; else bad "10. validate bad" "rc=$rc $out"; fi
jq '.[2].hooks = {install: "nope"}' "$ROOT/modules/apps/data/apps.linux.json" > "$tmp_home/bad-hook.json"
out="$(APPS_JSON_PATH="$tmp_home/bad-hook.json" "$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"hook 'nope' has no install handler"* ]]; then ok "11. validate reports hooks without a handler"; else bad "11. validate hook" "rc=$rc $out"; fi

# 12. missing or malformed catalog fails with a readable message
out="$(APPS_JSON_PATH="$tmp_home/missing.json" "$RIGZ" apps list 2>&1)" && rc=0 || rc=$?
echo '{ not json' > "$tmp_home/broken.json"
out2="$(APPS_JSON_PATH="$tmp_home/broken.json" "$RIGZ" apps list 2>&1)" && rc2=0 || rc2=$?
if [[ "$rc" -ne 0 && "$out" == *"App catalog not found"* && "$rc2" -ne 0 && "$out2" == *"is not a list of apps"* ]]; then ok "12. missing/malformed catalog gives a clear error"; else bad "12. catalog errors" "$out | $out2"; fi

# 13. -n without a value reports the problem instead of a raw shift error
out="$("$RIGZ" apps install -k 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 2 && "$out" == *"-k requires a value"* ]]; then ok "13. -k without a value is reported with exit 2"; else bad "13. missing value" "rc=$rc $out"; fi

# 14. a pinned deb is checked against its catalog sha256 before install, and the usr/bin
#     wrapper passes only the caller's arguments (no Electron scale flags to a plain program).
#     rigz hands a .deb over only when the file has the pinned sha256. The test puts its package
#     into the cache of rigz under its hash, so nothing is downloaded; the address of the catalog
#     answers nobody, so a hash that the file does not have ends in a refused install.
deb_src="$tmp_home/deb-src"; deb_home="$tmp_home/deb-home"; nosudo="$tmp_home/nosudo"
mkdir -p "$deb_src/DEBIAN" "$deb_src/opt/demo" "$deb_src/usr/bin" "$deb_home" "$nosudo"
printf 'Package: demo\nVersion: 1.0\nArchitecture: all\nMaintainer: t <t@example.com>\nDescription: test\n' > "$deb_src/DEBIAN/control"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "$DEMO_LOG"\n' > "$deb_src/opt/demo/demo"
chmod 755 "$deb_src/opt/demo/demo"
ln -s ../../opt/demo/demo "$deb_src/usr/bin/demo"
dpkg-deb --build --root-owner-group "$deb_src" "$tmp_home/demo.deb" >/dev/null
# sudo -n must fail, so the test never installs the package system-wide
printf '#!/bin/sh\nexit 1\n' > "$nosudo/sudo"; chmod +x "$nosudo/sudo"
# The catalog has one .deb for amd64, so the test names that architecture on every machine.
export RIGZ_PLATFORM_ARCH=amd64
demo_sha="$(sha256sum "$tmp_home/demo.deb" | cut -d' ' -f1)"
# demo_entry <sha256> [hooks as JSON]: the catalog entry of the demo package.
demo_entry() {
    jq -n --arg sha "$1" --argjson hooks "${2:-null}" \
        '[{key:"demo",source:"deb",package:"demo",bundle:"demo",category:"dev",recommended:false,description:"test",
           download:{version:"1.0",arch:["amd64"],files:{"linux/amd64":{url:"https://localhost:1/1.0/demo.deb",sha256:$sha}}}}
          | if $hooks then . + {hooks:$hooks} else . end]'
}
# cache_deb <sha256>: put the package into the cache of rigz as the file with that hash.
cache_deb() {
    mkdir -p "$XDG_CACHE_HOME/rigz/downloads/$1"
    cp "$tmp_home/demo.deb" "$XDG_CACHE_HOME/rigz/downloads/$1/demo.deb"
}
demo_catalog() {
    demo_entry "$1" > "$tmp_home/demo-apps.json"
    cache_deb "$1"
}
demo_install() {
    HOME="$deb_home" PATH="$nosudo:$PATH" APPS_JSON_PATH="$tmp_home/demo-apps.json" APPLICATIONS_DIR="$fake_apps" \
        "$RIGZ" apps install -k demo 2>&1
}
demo_catalog "$(printf '0%.0s' {1..64})"
bad_out="$(demo_install)" && bad_rc=0 || bad_rc=$?
bad_left="$( [[ -e "$deb_home/Applications/demo" ]] && echo present || echo absent)"
bad_cached="$( [[ -e "$XDG_CACHE_HOME/rigz/downloads/$(printf '0%.0s' {1..64})/demo.deb" ]] && echo kept || echo deleted)"
demo_catalog "$demo_sha"
good_out="$(demo_install)" && good_rc=0 || good_rc=$?
GK_SCALE=2 DEMO_LOG="$tmp_home/demo.log" "$deb_home/Applications/demo/bin/demo" one 'two words' 2>/dev/null || true
demo_args="$(cat "$tmp_home/demo.log" 2>/dev/null || true)"
demo_entry XYZ > "$tmp_home/demo-bad.json"
val_out="$(APPS_JSON_PATH="$tmp_home/demo-bad.json" "$RIGZ" apps validate 2>&1 || true)"
if [[ "$bad_rc" -ne 0 && "$bad_out" == *"The .deb of demo was not downloaded"* && "$bad_left" == absent && "$bad_cached" == deleted \
    && "$good_rc" -eq 0 && "$demo_args" == $'one\ntwo words' \
    && "$val_out" == *"sha256 must be 64 lowercase hex digits"* ]]; then
    ok "14. pinned deb: a file without the pinned sha256 is deleted and not installed, a match installs, and the usr/bin wrapper passes only the caller's arguments"
else
    bad "14. pinned deb" "bad_rc=$bad_rc left=$bad_left cached=$bad_cached | $bad_out | good_rc=$good_rc | $good_out | args=$demo_args | $val_out"
fi

# 15. core (recommended=true) vs optional (recommended=false) profile filtering in install and check
core_apps_dir="$tmp_home/CoreOnlyApps"
mkdir -p "$core_apps_dir"
while IFS= read -r b; do
    touch "$core_apps_dir/$b"
    chmod +x "$core_apps_dir/$b"
done < <(jq -r '.[] | select(.recommended == true) | .bundle' "$ROOT/modules/apps/data/apps.linux.json")
install_core_dry="$(APPLICATIONS_DIR="$tmp_home/EmptyApps" "$RIGZ" apps install -n 2>&1)"
install_all_dry="$(APPLICATIONS_DIR="$tmp_home/EmptyApps" "$RIGZ" apps install -a -n 2>&1)"
list_core_out="$(APPLICATIONS_DIR="$core_apps_dir" "$RIGZ" apps list -t core 2>&1)"
list_opt_out="$(APPLICATIONS_DIR="$core_apps_dir" "$RIGZ" apps list -t optional 2>&1)"
bad_tier_out="$("$RIGZ" apps list -t nope 2>&1)" && bad_tier_rc=0 || bad_tier_rc=$?
check_core_out="$(HOME="$tmp_home" PATH="$shim_bin:$PATH" APPLICATIONS_DIR="$core_apps_dir" "$RIGZ" apps check 2>&1)" && check_core_rc=0 || check_core_rc=$?
check_all_out="$(HOME="$tmp_home" PATH="$shim_bin:$PATH" APPLICATIONS_DIR="$core_apps_dir" "$RIGZ" apps check -a 2>&1)" && check_all_rc=0 || check_all_rc=$?
if [[ "$install_core_dry" == *"Microsoft.PowerToys"* && "$install_core_dry" != *"VideoLAN.VLC"* ]] \
    && [[ "$install_all_dry" == *"VideoLAN.VLC"* ]] \
    && [[ "$list_core_out" == *"powertoys"* && "$list_core_out" != *"vlc"* ]] \
    && [[ "$list_opt_out" == *"vlc"* && "$list_opt_out" != *"powertoys"* ]] \
    && [[ "$bad_tier_rc" -ne 0 && "$bad_tier_out" == *"Unknown tier"* ]] \
    && [[ "$check_core_rc" -eq 0 && "$check_core_out" == *"optional (not installed"* ]] \
    && [[ "$check_all_rc" -ne 0 && "$check_all_out" == *"missing (optional)"* ]]; then
    ok "15. default install/check targets core (recommended=true) apps while -a/--all and -t core|optional filter tiers"
else
    bad "15. core vs optional profile filtering" "core_rc=$check_core_rc all_rc=$check_all_rc | $install_core_dry | $check_core_out"
fi

# 16. GSUDO_BIN elevation wraps winget.exe on install and uninstall
gsudo_log="$tmp_home/gsudo-log"
cat > "$shim_bin/gsudo.exe" <<'GSHIM'
#!/usr/bin/env bash
echo "gsudo:$*" >> "$GSUDO_LOG"
# Real gsudo can print this and still exit 0 (seen with per-user installers such as PowerToys).
[[ -n "${GSUDO_DENY:-}" ]] && { echo "Access is denied."; exit 0; }
exec "$@"
GSHIM
chmod +x "$shim_bin/gsudo.exe"
rm -f "$fake_apps/Code.exe"
gsudo_install_out="$(GSUDO_BIN="$shim_bin/gsudo.exe" GSUDO_LOG="$gsudo_log" run_vscode_app "$RIGZ" apps install -k vscode 2>&1)"
touch "$fake_apps/peazip.exe"
gsudo_uninstall_out="$(HOME="$tmp_home" PATH="$shim_bin:$PATH" GSUDO_BIN="$shim_bin/gsudo.exe" GSUDO_LOG="$gsudo_log" APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps uninstall -k peazip 2>&1)"
if [[ -f "$gsudo_log" ]] \
    && grep -q "gsudo:$shim_bin/winget.exe install --exact --id Microsoft.VisualStudioCode .*--silent --disable-interactivity" "$gsudo_log" \
    && grep -q "gsudo:$shim_bin/winget.exe uninstall --exact --id Giorgiotani.Peazip .*--silent --disable-interactivity" "$gsudo_log"; then
    ok "16. GSUDO_BIN elevates winget.exe with --silent --disable-interactivity on install and uninstall"
else
    bad "16. GSUDO_BIN elevation" "$gsudo_install_out | $gsudo_uninstall_out | $(cat "$gsudo_log" 2>/dev/null || true)"
fi

# 17-18. a winget install that exits 0 but installs nothing is retried unelevated, then reported
rm -f "$fake_apps/Code.exe"
deny_out="$(GSUDO_DENY=1 GSUDO_BIN="$shim_bin/gsudo.exe" GSUDO_LOG="$gsudo_log" run_vscode_app "$RIGZ" apps install -k vscode 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$deny_out" == *"Access is denied."* && "$deny_out" == *"Retrying vscode via winget without elevation"* && "$deny_out" == *"Installed vscode"* && -f "$fake_apps/Code.exe" ]]; then
    ok "17. elevation denied with exit 0 falls back to an unelevated winget install"
else bad "17. gsudo denied retry" "rc=$rc $deny_out"; fi
rm -f "$fake_apps/Code.exe"
noop_out="$(WINGET_NOOP=1 GSUDO_DENY=1 GSUDO_BIN="$shim_bin/gsudo.exe" GSUDO_LOG="$gsudo_log" run_vscode_app "$RIGZ" apps install -k vscode 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$noop_out" == *"vscode not found after winget install"* && "$noop_out" != *"Installed vscode"* ]]; then
    ok "18. winget exit 0 without the app on disk is reported as a failure, not success"
else bad "18. silent winget failure" "rc=$rc $noop_out"; fi

# 19-23. retired apps: reported by check/install, removed by uninstall -r, linted by validate; -j emits JSON
retired_apps="$tmp_home/retired-apps"; mkdir -p "$retired_apps"
touch "$retired_apps/Code.exe" "$retired_apps/Old.exe"
retired_json="$tmp_home/retired.json"
printf '[{"key":"old","source":"winget","package":"Vendor.Old","bundle":"Old.exe","replaced_by":"vscode","reason":"superseded"}]' > "$retired_json"
run_retired() { APPS_RETIRED_JSON_PATH="$retired_json" APPLICATIONS_DIR="$retired_apps" "$@"; }
out="$(run_retired "$RIGZ" apps check -k vscode 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"old"*"retired"*"replaced by vscode"*"rigz apps uninstall -r"* ]]; then ok "19. check reports an installed retired app and fails"; else bad "19. check retired" "rc=$rc $out"; fi
out="$(run_retired "$RIGZ" apps uninstall -r -n 2>&1)"
if [[ -e "$retired_apps/Old.exe" && "$out" == *"winget.exe uninstall --exact --id Vendor.Old"* ]]; then ok "20. uninstall -r -n previews removal and keeps the app"; else bad "20. retired dry-run" "$out"; fi
out="$(run_retired "$RIGZ" apps uninstall -r -k vscode 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"-r cannot be combined"* ]]; then ok "21. uninstall -r rejects -k/-C"; else bad "21. -r with -n" "rc=$rc $out"; fi
out="$(run_retired "$RIGZ" apps check -j -k vscode 2>/dev/null)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 ]] && jq -e '.apps[0].key == "vscode" and .apps[0].installed == true and .apps[0].default_handler == null and .retired[0].key == "old" and .retired[0].installed == true and .summary.retired_installed == 1 and .summary.missing_required == 0' <<<"$out" >/dev/null; then ok "22. check -j reports apps and retired apps and exits 1 while a retired app is installed"; else bad "22. check -j" "rc=$rc $out"; fi
rm -f "$retired_apps/Old.exe"
out="$(run_retired "$RIGZ" apps check -j -k vscode 2>/dev/null)" && rc=0 || rc=$?
out2="$(run_retired "$RIGZ" apps uninstall -r 2>&1)"
out3="$(run_retired "$RIGZ" apps list -j 2>/dev/null)"
if [[ "$rc" -eq 0 && "$out2" == *"No retired apps installed"* ]] && jq -e --argjson n "$app_count" '(.apps | length) == $n' <<<"$out3" >/dev/null; then ok "23. clean state: check -j exits 0, uninstall -r is a no-op, list -j emits every app"; else bad "23. clean retired state" "rc=$rc $out2 | $out3"; fi
printf '[{"key":"old","source":"cask","package":"x","bundle":"Old.exe","replaced_by":"nope","reason":"r"},{"key":"vscode","source":"winget","package":"x","bundle":"Code.exe","replaced_by":"vscode","reason":"r"}]' > "$tmp_home/retired-bad.json"
out="$(APPS_RETIRED_JSON_PATH="$tmp_home/retired-bad.json" "$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"unknown source cask"* && "$out" == *"replaced_by nope is not a key"* && "$out" == *"retired vscode: still listed"* ]]; then ok "24. validate lints modules/apps/data/apps-retired.linux.json"; else bad "24. validate retired" "rc=$rc $out"; fi

# 25. win_exe_arg: a /mnt/c path reaches gsudo.exe as C:\..., since gsudo exits 0 on "Access is denied." for a WSL path
wslpath_bin="$tmp_home/wslpath-bin"; mkdir -p "$wslpath_bin"
cat > "$wslpath_bin/wslpath" <<'WPSHIM'
#!/usr/bin/env bash
[[ "$1" == "-w" ]] || exit 1
p="${2#/mnt/c/}"; printf 'C:\\%s\n' "${p//\//\\}"
WPSHIM
chmod +x "$wslpath_bin/wslpath"
out="$(PATH="$wslpath_bin:$PATH" bash -c 'source "$1/lib/common.sh"; win_exe_arg /mnt/c/Users/u/AppData/Local/Microsoft/WindowsApps/winget.exe; win_exe_arg winget.exe; win_exe_arg /tmp/shim/winget.exe' _ "$ROOT" 2>&1)"
expected='C:\Users\u\AppData\Local\Microsoft\WindowsApps\winget.exe
winget.exe
/tmp/shim/winget.exe'
if [[ "$out" == "$expected" ]]; then ok "25. win_exe_arg converts /mnt/c paths for gsudo.exe and keeps bare names and shims"; else bad "25. win_exe_arg" "$out"; fi

# 26-27. libicu hook: without a system libicu, a user-space deb install bundles the newest libicuNN
#        from the archive (stubs, no network) into the app's library directory; check reports it.
icu_src="$tmp_home/icu-src"; icu_bin="$tmp_home/icu-bin"; icu_home="$tmp_home/icu-home"
mkdir -p "$icu_src/DEBIAN" "$icu_src/usr/lib/x86_64-linux-gnu" "$icu_bin" "$icu_home"
printf 'Package: libicu78\nVersion: 78\nArchitecture: all\nMaintainer: t <t@example.com>\nDescription: test\n' > "$icu_src/DEBIAN/control"
touch "$icu_src/usr/lib/x86_64-linux-gnu/libicuuc.so.78"
dpkg-deb --build --root-owner-group "$icu_src" "$tmp_home/libicu78.deb" >/dev/null
cp "$nosudo/sudo" "$icu_bin/sudo"
cat > "$icu_bin/ldconfig" <<'LSHIM'
#!/usr/bin/env bash
[[ -n "${SYSTEM_ICU:-}" ]] && echo "	libicuuc.so.74 (libc6,x86-64) => /usr/lib/x86_64-linux-gnu/libicuuc.so.74"
echo "	libc.so.6 (libc6,x86-64) => /usr/lib/x86_64-linux-gnu/libc.so.6"
LSHIM
cat > "$icu_bin/apt-cache" <<'ASHIM'
#!/usr/bin/env bash
[[ "$1" == "pkgnames" ]] && printf 'libicu-dev\nlibicu9\nlibicu78\nlibicu74\n'
ASHIM
cat > "$icu_bin/apt-get" <<'GSHIM2'
#!/usr/bin/env bash
echo "$*" >> "$ICU_LOG"
[[ "$1" == "download" && "$2" == "libicu78" ]] && cp "$ICU_DEB" "./libicu78_78_amd64.deb"
GSHIM2
chmod +x "$icu_bin"/*
demo_entry "$demo_sha" '{"install":"libicu","check":"libicu"}' > "$tmp_home/icu-apps.json"
icu_run() {
    HOME="$icu_home" PATH="$icu_bin:$PATH" APPS_JSON_PATH="$tmp_home/icu-apps.json" APPLICATIONS_DIR="$fake_apps" \
        ICU_LOG="$tmp_home/icu-log" ICU_DEB="$tmp_home/libicu78.deb" "$RIGZ" apps "$@" 2>&1
}
# The same without what rigz writes to its error output, for an answer that is JSON.
icu_json() {
    HOME="$icu_home" PATH="$icu_bin:$PATH" APPS_JSON_PATH="$tmp_home/icu-apps.json" APPLICATIONS_DIR="$fake_apps" \
        ICU_LOG="$tmp_home/icu-log" ICU_DEB="$tmp_home/libicu78.deb" "$RIGZ" apps "$@" 2>/dev/null
}
icu_out="$(icu_run install -k demo)" && icu_rc=0 || icu_rc=$?
icu_check="$(icu_run check -k demo)" || true
icu_again="$(icu_run install -k demo)" || true
if [[ "$icu_rc" -eq 0 && -f "$icu_home/Applications/demo/usr/lib/x86_64-linux-gnu/libicuuc.so.78" \
    && "$(cat "$tmp_home/icu-log")" == "download libicu78" && "$icu_out" == *"Bundled libicu78"* \
    && "$icu_check" == *"[libicu bundled]"* && "$icu_again" != *"Bundling"* ]]; then
    ok "26. libicu hook bundles the newest libicuNN into a user-space install once, and check reports it"
else
    bad "26. libicu hook" "rc=$icu_rc | $icu_out | $icu_check | $icu_again | $(cat "$tmp_home/icu-log" 2>/dev/null || true)"
fi
rm -rf "$icu_home/Applications" "$tmp_home/icu-log"
sys_out="$(SYSTEM_ICU=1 icu_run install -k demo)" && sys_rc=0 || sys_rc=$?
if [[ "$sys_rc" -eq 0 && ! -e "$tmp_home/icu-log" && "$sys_out" != *"Bundling"* ]]; then
    ok "27. libicu hook does nothing when the system has libicu"
else
    bad "27. libicu hook with system libicu" "rc=$sys_rc | $sys_out"
fi

# 27b. check counts an installed app whose check hook fails (libicu missing) as a problem, in text and JSON
miss_check="$(icu_run check -k demo)" && miss_rc=0 || miss_rc=$?
miss_json="$(icu_json check -k demo -j)" && miss_json_rc=0 || miss_json_rc=$?
if [[ "$miss_rc" -ne 0 && "$miss_check" == *"❌  demo"*"[libicu missing, the app will not start — run: rigz apps install -k demo]"* \
    && "$miss_json_rc" -ne 0 \
    && "$(jq -r '[.apps[0].installed, .apps[0].healthy, .summary.unhealthy, (.apps[0].note | startswith("libicu missing"))] | join(" ")' <<<"$miss_json")" == "true false 1 true" ]]; then
    ok "27b. check and check -j report an installed app without libicu as unhealthy and exit non-zero"
else
    bad "27b. unhealthy app" "rc=$miss_rc $miss_check | json rc=$miss_json_rc $miss_json"
fi

# 28-29. a deb app that runs from its install directory: install -f and uninstall refuse with exit 3,
#        a dry run reports it, another app's process does not count, and -q quits it first
sleeper="$deb_home/Applications/demo/opt/demo/sleep"
cp "$(command -v sleep)" "$sleeper"
"$sleeper" 30 &
sleeper_pid=$!
run_demo() {
    HOME="$deb_home" PATH="$nosudo:$PATH" APPS_JSON_PATH="$tmp_home/demo-apps.json" APPLICATIONS_DIR="$fake_apps" \
        QUIT_WAIT_SECONDS=2 "$RIGZ" apps "$@" 2>&1 </dev/null
}
busy_install="$(run_demo install -k demo -f)" && busy_install_rc=0 || busy_install_rc=$?
busy_uninstall="$(run_demo uninstall -k demo)" && busy_uninstall_rc=0 || busy_uninstall_rc=$?
busy_dry="$(run_demo install -k demo -f -n)" && busy_dry_rc=0 || busy_dry_rc=$?
busy_left="$( [[ -x "$sleeper" ]] && echo present || echo absent)"
if [[ "$busy_install_rc" -eq 4 && "$busy_install" == *"demo is running (PID $sleeper_pid): quit it, or let rigz quit it: rigz apps install -k demo -f -Q"* \
    && "$busy_uninstall_rc" -eq 4 && "$busy_uninstall" == *"rigz apps uninstall -k demo -Q"* \
    && "$busy_dry_rc" -eq 0 && "$busy_dry" == *"[dry-run] demo is running (PID $sleeper_pid): the real run refuses unless -Q quits it first"* \
    && "$busy_left" == present ]]; then
    ok "28. a running deb app blocks install -f and uninstall with exit 4, and a dry run reports it"
else
    bad "28. running deb app" "install rc=$busy_install_rc $busy_install | uninstall rc=$busy_uninstall_rc $busy_uninstall | dry rc=$busy_dry_rc $busy_dry | left=$busy_left"
fi
# Another app running from its own directory does not block demo; -Q quits demo's own process.
mkdir -p "$deb_home/Applications/other"
cp "$(command -v sleep)" "$deb_home/Applications/other/sleep"
"$deb_home/Applications/other/sleep" 30 &
other_pid=$!
quit_out="$(run_demo install -k demo -f -Q)" && quit_rc=0 || quit_rc=$?
sleeper_gone="$(kill -0 "$sleeper_pid" 2>/dev/null && echo alive || echo gone)"
other_alive="$(kill -0 "$other_pid" 2>/dev/null && echo alive || echo gone)"
kill "$sleeper_pid" "$other_pid" 2>/dev/null || true
wait "$sleeper_pid" "$other_pid" 2>/dev/null || true
if [[ "$quit_rc" -eq 0 && "$quit_out" == *"Closing demo (pid $sleeper_pid)"* && "$quit_out" == *"Installed demo"* \
    && "$sleeper_gone" == gone && "$other_alive" == alive ]]; then
    ok "29. -Q quits a running deb app before the reinstall and leaves other apps running"
else
    bad "29. -Q deb" "rc=$quit_rc $quit_out | demo=$sleeper_gone other=$other_alive"
fi

# 30-32. winget apps: tasklist.exe and taskkill.exe stubs share a list of running images
win_state="$tmp_home/win-running"
cat > "$shim_bin/tasklist" <<'TSHIM'
#!/usr/bin/env bash
[[ -f "$WIN_STATE" ]] || exit 0
while IFS= read -r n; do [[ -n "$n" ]] && printf '"%s","%s","Console","1","1 K"\n' "$n" "$(( ${#n} * 100 ))"; done < "$WIN_STATE"
TSHIM
cat > "$shim_bin/taskkill" <<'KSHIM'
#!/usr/bin/env bash
echo "$*" >> "$WIN_STATE.log"
force=0; image=""
while [[ $# -gt 0 ]]; do case "$1" in /F) force=1 ;; /IM) image="$2"; shift ;; esac; shift; done
# A tray app ignores the graceful close (it has no window to close).
[[ "$force" -eq 0 && -n "${WIN_TRAY:-}" ]] && exit 1
grep -vixF -- "$image" "$WIN_STATE" > "$WIN_STATE.new" || true
mv "$WIN_STATE.new" "$WIN_STATE"
KSHIM
chmod +x "$shim_bin/tasklist" "$shim_bin/taskkill"
touch "$fake_apps/Code.exe" "$fake_apps/wt.exe"
: > "$winget_log"
run_win() {
    tr ' ' '\n' <<<"$1" > "$win_state"; rm -f "$win_state.log"
    WIN_STATE="$win_state" TASKLIST_BIN="$shim_bin/tasklist" TASKKILL_BIN="$shim_bin/taskkill" QUIT_WAIT_SECONDS=1 \
        run_vscode_app "$RIGZ" apps "${@:2}" 2>&1 </dev/null
}
busy_in="$(run_win "code.exe" install -k vscode -f)" && busy_in_rc=0 || busy_in_rc=$?
busy_un="$(run_win "Code.exe" uninstall -k vscode)" && busy_un_rc=0 || busy_un_rc=$?
idle_in="$(run_win "Other.exe" install -k vscode -f)" && idle_in_rc=0 || idle_in_rc=$?
if [[ "$busy_in_rc" -eq 4 && "$busy_in" == *"vscode is running (Windows PID 800): quit it, or let rigz quit it: rigz apps install -k vscode -f -Q"* \
    && "$busy_un_rc" -eq 4 && "$busy_un" == *"rigz apps uninstall -k vscode -Q"* \
    && -f "$fake_apps/Code.exe" && "$idle_in_rc" -eq 0 && "$(grep -c 'Microsoft.VisualStudioCode' "$winget_log")" == 1 ]]; then
    ok "30. a running winget app blocks install -f and uninstall with exit 4, and installs once it is closed"
else
    bad "30. running winget app" "in rc=$busy_in_rc $busy_in | un rc=$busy_un_rc $busy_un | idle rc=$idle_in_rc $idle_in | $(cat "$winget_log")"
fi
quit_win="$(run_win "Code.exe" install -k vscode -f -Q)" && quit_win_rc=0 || quit_win_rc=$?
quit_win_log="$(cat "$win_state.log" 2>/dev/null || true)"
tray_win="$(WIN_TRAY=1 run_win "Code.exe" install -k vscode -f -Q)" && tray_win_rc=0 || tray_win_rc=$?
tray_win_log="$(cat "$win_state.log" 2>/dev/null || true)"
if [[ "$quit_win_rc" -eq 0 && "$quit_win_log" == "/IM Code.exe" && "$quit_win" == *"Installed vscode"* \
    && "$tray_win_rc" -eq 0 && "$tray_win_log" == $'/IM Code.exe\n/F /T /IM Code.exe' && "$tray_win" == *"did not close; forcing it to quit"* ]]; then
    ok "31. -Q closes a running winget app gracefully, and forces a tray app that ignores the close"
else
    bad "31. -q winget" "rc=$quit_win_rc log=$quit_win_log | tray rc=$tray_win_rc log=$tray_win_log | $tray_win"
fi
wt_busy="$(run_win "WindowsTerminal.exe" install -k windows-terminal -f)" && wt_busy_rc=0 || wt_busy_rc=$?
wt_inside="$(WT_SESSION=x run_win "WindowsTerminal.exe" install -k windows-terminal -f -Q)" && wt_inside_rc=0 || wt_inside_rc=$?
wt_inside_dry="$(WT_SESSION=x run_win "WindowsTerminal.exe" install -k windows-terminal -f -n)" && wt_inside_dry_rc=0 || wt_inside_dry_rc=$?
wt_launcher="$(run_win "wt.exe" install -k windows-terminal -f)" && wt_launcher_rc=0 || wt_launcher_rc=$?
jq '(.[] | select(.key == "vscode")).process = "Code" | (.[] | select(.key == "gitkraken")).process = "x.exe"' "$ROOT/modules/apps/data/apps.linux.json" > "$tmp_home/bad-process.json"
proc_val="$(APPS_JSON_PATH="$tmp_home/bad-process.json" "$RIGZ" apps validate 2>&1)" || true
if [[ "$wt_busy_rc" -eq 4 && "$wt_busy" == *"windows-terminal is running"* \
    && "$wt_inside_rc" -eq 4 && "$wt_inside" == *"this shell runs inside it: run 'rigz apps install -k windows-terminal' from PowerShell"* \
    && ! -f "$win_state.log" && "$wt_launcher_rc" -eq 0 \
    && "$wt_inside_dry_rc" -eq 0 && "$wt_inside_dry" == *"[dry-run] windows-terminal is running"*"hosts this shell"* \
    && "$proc_val" == *"process must be a Windows image name ending with .exe"* && "$proc_val" == *"process is only used for winget apps"* ]]; then
    ok "32. the process field names the running image (WindowsTerminal.exe, not wt.exe), rigz never quits the terminal it runs in, and validate lints the field"
else
    bad "32. process field" "wt rc=$wt_busy_rc $wt_busy | inside rc=$wt_inside_rc $wt_inside | dry rc=$wt_inside_dry_rc $wt_inside_dry | launcher rc=$wt_launcher_rc $wt_launcher | $proc_val"
fi

# 33. install and uninstall headers name where the selected apps come from
first_line() { local out; out="$(APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps "$@" 2>/dev/null || true)"; printf '%s' "${out%%$'\n'*}"; }
hdr_deb="$(first_line install -k sourcegit -f -n)"
hdr_win="$(first_line install -k peazip -f -n)"
hdr_both="$(first_line install -C dev -n)"
hdr_un="$(first_line uninstall -k peazip -n)"
if [[ "$hdr_deb" == "==> Installing WSLg apps (.deb)..." && "$hdr_win" == "==> Installing Windows apps (winget.exe)..." \
    && "$hdr_both" == "==> Installing Windows apps (winget.exe) and WSLg apps (.deb)..." && "$hdr_un" == "==> Uninstalling Windows apps (winget.exe)..." ]]; then
    ok "33. install and uninstall headers name the sources of the selected apps"
else
    bad "33. headers" "$hdr_deb | $hdr_win | $hdr_both | $hdr_un"
fi

printf "apps catalog tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
