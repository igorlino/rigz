#!/usr/bin/env bash
# Unit tests for the modules/apps/data/apps.macos.json catalog tooling: duti default handlers, uninstall, bundle -g, validate.
# Install/list/check basics live in test-tool-and-apps.sh.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_macos; then
    printf "  ⏭ apps tests, macOS part (skipped, needs macOS)\n"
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

app_count="$(jq length "$ROOT/modules/apps/data/apps.macos.json")"
fake_apps="$tmp_home/Applications"
fake_services="$tmp_home/Library/Services"
mkdir -p "$fake_apps"

# 1. default handler is set through duti when the app is not yet default, and left alone afterwards
shim_bin="$tmp_home/shim-bin"; shim_state="$tmp_home/duti-state"; shim_log="$tmp_home/duti-log"
mkdir -p "$shim_bin" "$shim_state" "$fake_apps/MDHero.app"
cat > "$shim_bin/duti" <<'SHIM'
#!/usr/bin/env bash
# fake duti: -d <uti> prints the stored handler; -s <bid> <uti> all stores it (fails when DUTI_FAIL is set)
if [[ "$1" == "-d" ]]; then cat "$DUTI_STATE/$2" 2>/dev/null || true; exit 0; fi
if [[ "$1" == "-s" ]]; then
    [[ -n "${DUTI_FAIL:-}" ]] && exit 1
    echo "$*" >> "$DUTI_LOG"; echo "$2" > "$DUTI_STATE/$3"; exit 0
fi
SHIM
chmod +x "$shim_bin/duti"
run_mdhero() { PATH="$shim_bin:$PATH" DUTI_STATE="$shim_state" DUTI_LOG="$shim_log" APPLICATIONS_DIR="$fake_apps" "$@"; }
out="$(run_mdhero "$RIGZ" apps install -k mdhero 2>&1)"
if [[ "$out" == *"Set mdhero as default app for: net.daringfireball.markdown"* && "$(cat "$shim_log")" == "-s com.mdhero.app net.daringfireball.markdown all" ]]; then ok "1. install -k mdhero runs duti -s with the catalog bundle id and UTI"; else bad "1. duti -s" "$out | log: $(cat "$shim_log" 2>/dev/null)"; fi
out="$(run_mdhero "$RIGZ" apps install -k mdhero 2>&1)"
if [[ "$out" == *"already default for all its file types"* && "$(wc -l < "$shim_log" | tr -d ' ')" == "1" ]]; then ok "2. second install does not call duti -s again"; else bad "2. idempotent defaults" "$out"; fi
out="$(run_mdhero "$RIGZ" apps check -k mdhero 2>&1)"
if [[ "$out" == *"[default app for its file types]"* ]]; then ok "3. check reports mdhero as default app"; else bad "3. check default" "$out"; fi
rm -f "${shim_state:?}"/*
out="$(DUTI_FAIL=1 run_mdhero "$RIGZ" apps install -k mdhero 2>&1)"
if [[ "$out" == *"Failed to set mdhero default for: net.daringfireball.markdown"* ]]; then ok "4. duti -s failure is reported"; else bad "4. duti failure" "$out"; fi

# 5. uninstall previews per source and refuses to remove everything
out="$("$RIGZ" apps uninstall 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 2 && "$out" == *"needs -k <app>, -C <category>, -s <source>, or -r"* ]]; then ok "5. uninstall without -k/-C is refused with exit 2"; else bad "5. uninstall guard" "rc=$rc $out"; fi
mkdir -p "$fake_apps/Ghostty.app" "$fake_apps/Amphetamine.app"
out="$(APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps uninstall -k ghostty -n 2>&1)"
out2="$(APPLICATIONS_DIR="$fake_apps" "$RIGZ" apps uninstall -k amphetamine -n 2>&1)"
if [[ "$out" == *"brew uninstall --cask ghostty"* && "$out2" == *"sudo mas uninstall 937984704"* ]]; then ok "6. uninstall -n previews cask and mas removal"; else bad "6. uninstall dry-run" "$out | $out2"; fi

# 7. uninstall of a GitHub DMG app removes the bundle and its Quick Actions
mkdir -p "$fake_apps/PeaZip.app" "$fake_services/PeaZip, add to archive.workflow"
out="$(HOME="$tmp_home" APPLICATIONS_DIR="$fake_apps" SERVICES_DIR="$fake_services" "$RIGZ" apps uninstall -k peazip 2>&1)"
if [[ ! -d "$fake_apps/PeaZip.app" && ! -d "$fake_services/PeaZip, add to archive.workflow" && "$out" == *"Uninstalled peazip"* ]]; then ok "7. uninstall -k peazip removes the app and Quick Actions"; else bad "7. peazip uninstall" "$out"; fi

# 8. bundle -g regenerates the curated-apps block of a drifted Brewfile
cp "$ROOT/modules/apps/data/Brewfile.macos" "$tmp_home/Brewfile"
grep -vx 'cask "ghostty"' "$ROOT/modules/apps/data/Brewfile.macos" > "$tmp_home/Brewfile"
out="$(BREWFILE_PATH="$tmp_home/Brewfile" "$RIGZ" apps bundle -g 2>&1)"
if cmp -s "$tmp_home/Brewfile" "$ROOT/modules/apps/data/Brewfile.macos" && [[ "$out" == *"Regenerated"* ]]; then ok "8. bundle -g restores the generated Brewfile block"; else bad "8. bundle -g" "$out"; fi

# 9-11. validate passes on the repo catalog and rejects a broken one
out="$("$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"valid ($app_count apps)"* ]]; then ok "9. validate passes on modules/apps/data/apps.macos.json"; else bad "9. validate" "rc=$rc $out"; fi
jq '. + [.[0] | .category = "utilty"] | .[1].source = "pip" | .[2].hooks = {install: "nope"}' "$ROOT/modules/apps/data/apps.macos.json" > "$tmp_home/bad.json"
out="$(APPS_JSON_PATH="$tmp_home/bad.json" "$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"duplicate key: amphetamine"* && "$out" == *"unknown source pip"* ]]; then ok "10. validate reports duplicate keys and unknown sources"; else bad "10. validate bad" "rc=$rc $out"; fi
jq '.[2].hooks = {install: "nope"}' "$ROOT/modules/apps/data/apps.macos.json" > "$tmp_home/bad-hook.json"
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

# 14. retired apps: install/check report them, uninstall -r removes them and re-applies the replacement's defaults
retired_apps="$tmp_home/retired-apps"; mkdir -p "$retired_apps/QuickMD.app" "$retired_apps/MDHero.app"
rm -f "${shim_state:?}"/* "$shim_log"
run_retired() { PATH="$shim_bin:$PATH" DUTI_STATE="$shim_state" DUTI_LOG="$shim_log" APPLICATIONS_DIR="$retired_apps" "$@"; }
out="$(run_retired "$RIGZ" apps check -k mdhero 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"quickmd"*"retired"*"replaced by mdhero"*"rigz apps uninstall -r"* ]]; then ok "14. check reports an installed retired app and fails"; else bad "14. check retired" "rc=$rc $out"; fi
out="$(run_retired "$RIGZ" apps uninstall -r -n 2>&1)"
if [[ -d "$retired_apps/QuickMD.app" && "$out" == *"brew uninstall --cask b451c/quickmd/quickmd"* ]]; then ok "15. uninstall -r -n previews removal and keeps the app"; else bad "15. retired dry-run" "$out"; fi
out="$(run_retired "$RIGZ" apps uninstall -r -k mdhero 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"-r cannot be combined"* ]]; then ok "16. uninstall -r rejects -k/-C"; else bad "16. -r with -n" "rc=$rc $out"; fi
rmdir "$retired_apps/QuickMD.app"
out="$(run_retired "$RIGZ" apps uninstall -r 2>&1)"
if [[ "$out" == *"No retired apps installed"* ]]; then ok "17. uninstall -r with nothing retired installed is a no-op"; else bad "17. retired no-op" "$out"; fi

# 18. validate catches a retired entry whose replacement is unknown or that is still in the catalog
printf '[{"key":"old","source":"cask","package":"old","bundle":"Old.app","replaced_by":"nope","reason":"r"},{"key":"mdhero","source":"cask","package":"mdhero","bundle":"MDHero.app","replaced_by":"mdhero","reason":"r"}]' > "$tmp_home/retired-bad.json"
out="$(APPS_RETIRED_JSON_PATH="$tmp_home/retired-bad.json" "$RIGZ" apps validate 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 && "$out" == *"replaced_by nope is not a key"* && "$out" == *"retired mdhero: still listed"* ]]; then ok "18. validate lints modules/apps/data/apps-retired.macos.json"; else bad "18. validate retired" "rc=$rc $out"; fi

# 19. -j prints JSON for list and check; check keeps its exit code and flags retired apps still installed
mkdir -p "$retired_apps/QuickMD.app"
out="$(run_retired "$RIGZ" apps check -j -k mdhero 2>/dev/null)" && rc=0 || rc=$?
if [[ "$rc" -ne 0 ]] && jq -e '.apps[0].key == "mdhero" and .apps[0].installed == true and .retired[0].key == "quickmd" and .retired[0].installed == true and .summary.retired_installed == 1 and .summary.missing_required == 0' <<<"$out" >/dev/null; then ok "19. check -j reports apps and retired apps and exits 1 while a retired app is installed"; else bad "19. check -j" "rc=$rc $out"; fi
rmdir "$retired_apps/QuickMD.app"
out="$(run_retired "$RIGZ" apps check -j -k mdhero 2>/dev/null)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 ]] && jq -e '.summary.retired_installed == 0' <<<"$out" >/dev/null; then ok "20. check -j exits 0 once nothing is missing or retired"; else bad "20. check -j clean" "rc=$rc $out"; fi
out="$(run_retired "$RIGZ" apps list -j 2>/dev/null)"
if jq -e --argjson n "$app_count" '(.apps | length) == $n and (.apps | all(has("tier") and has("installed")))' <<<"$out" >/dev/null; then ok "21. list -j emits every catalog app"; else bad "21. list -j" "$out"; fi

# 22-27. Mac App Store: deferred without a terminal, failures propagate, -s filters by source
mas_bin="$tmp_home/mas-bin"
mas_log="$tmp_home/mas.log"
mas_apps="$tmp_home/mas-apps"
mkdir -p "$mas_bin" "$mas_apps"
for cmd in mas open brew; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$MAS_LOG"\n[[ "%s" == mas ]] && exit "${MAS_RC:-1}"\nexit 0\n' "$cmd" "$cmd" > "$mas_bin/$cmd"
    chmod +x "$mas_bin/$cmd"
done
run_mas() { PATH="$mas_bin:$PATH" MAS_LOG="$mas_log" APPLICATIONS_DIR="$mas_apps" USER_APPLICATIONS_DIR="$mas_apps" "$@"; }
: > "$mas_log"
out="$(run_mas "$RIGZ" apps install -k amphetamine </dev/null 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 3 && "$out" == *"Deferred Mac App Store apps: amphetamine"* && "$out" == *"rigz apps install -s mas"* && ! -s "$mas_log" ]]; then
    ok "22. install defers mas apps without a terminal (exit 3, no mas or open call)"
else
    bad "22. mas deferral" "rc=$rc $out | log: $(cat "$mas_log")"
fi
: > "$mas_log"
out="$(RIGZ_MAS_READY=yes run_mas "$RIGZ" apps install -k amphetamine </dev/null 2>&1)" && rc=0 || rc=$?
log="$(cat "$mas_log")"
if [[ "$rc" -eq 1 && "$log" == *"mas install 937984704"* && "$log" == *"mas get 937984704"* && "$log" == *"open macappstore://"* ]]; then
    ok "23. a failed mas install falls back to mas get and fails the run"
else
    bad "23. mas failure" "rc=$rc $out | log: $log"
fi
: > "$mas_log"
out="$(MAS_RC=0 RIGZ_MAS_READY=yes run_mas "$RIGZ" apps install -k amphetamine </dev/null 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"Could not install amphetamine"* ]]; then ok "24. mas exiting 0 without the app is a failure"; else bad "24. mas no bundle" "rc=$rc $out"; fi
out="$("$RIGZ" apps list -s mas 2>&1)"
bad_src="$("$RIGZ" apps list -s pip 2>&1)" && rc=0 || rc=$?
if [[ "$out" == *"amphetamine"* && "$out" != *"ghostty"* && "$rc" -eq 2 && "$bad_src" == *'Unknown source "pip"'* ]]; then ok "25. -s filters by source and rejects unknown sources"; else bad "25. -s filter" "$out | rc=$rc $bad_src"; fi
out="$("$RIGZ" apps install -s mas -n -f 2>&1)"
if [[ "$out" == *"mas install 937984704"* && "$out" != *"brew install --cask"* ]]; then ok "26. install -s mas only touches Mac App Store apps"; else bad "26. install -s mas" "$out"; fi
printf '#!/usr/bin/env bash\necho "brew $* skip=${HOMEBREW_BUNDLE_MAS_SKIP:-}" >> "$MAS_LOG"\n' > "$mas_bin/brew"
: > "$mas_log"
run_mas "$RIGZ" apps bundle -i </dev/null >/dev/null 2>&1 || true
if grep -q 'bundle install.*skip=937984704' "$mas_log"; then ok "27. bundle -i skips Mac App Store lines without a terminal"; else bad "27. bundle mas skip" "$(cat "$mas_log")"; fi

# 28-32. Running apps: install -f and uninstall never replace a running app's files. Without -Q they
#        refuse with exit 4, -Q quits the app first (AppleScript, then signals), a dry run reports,
#        and an app that hosts this shell is never quit from inside itself.
run_dir="$tmp_home/running"
mkdir -p "$run_dir/bin" "$run_dir/Applications/CotEditor.app/Contents/MacOS"
run_app="$(cd -P "$run_dir/Applications/CotEditor.app" && pwd)"
# ps: the process list comes from $RUN_PS (empty file: nothing runs); an ancestor lookup answers
# $RUN_HOST_PPID when set (the app hosts this shell), else asks the real ps.
cat > "$run_dir/bin/ps" <<'STUB'
#!/usr/bin/env bash
if [[ "$*" == *-axww* ]]; then cat "$RUN_PS" 2>/dev/null; exit 0; fi
if [[ -n "${RUN_HOST_PPID:-}" && "$*" == *ppid=* ]]; then echo "$RUN_HOST_PPID"; exit 0; fi
exec /bin/ps "$@"
STUB
# osascript: a normal quit empties the process list unless RUN_STUBBORN is set.
cat > "$run_dir/bin/osascript" <<'STUB'
#!/usr/bin/env bash
echo "osascript $*" >> "$RUN_LOG"
[[ -n "${RUN_STUBBORN:-}" ]] || : > "$RUN_PS"
STUB
printf '#!/usr/bin/env bash\necho com.coteditor.CotEditor\n' > "$run_dir/bin/plistbuddy"
printf '#!/usr/bin/env bash\necho "brew $*" >> "$RUN_LOG"\n' > "$run_dir/bin/brew"
chmod +x "$run_dir/bin/"*
run_apps() {
    PATH="$run_dir/bin:$PATH" PS_BIN="$run_dir/bin/ps" OSASCRIPT_BIN="$run_dir/bin/osascript" PLISTBUDDY_BIN="$run_dir/bin/plistbuddy" \
        RUN_PS="$run_dir/ps.txt" RUN_LOG="$run_dir/log" APPLICATIONS_DIR="$run_dir/Applications" USER_APPLICATIONS_DIR="$run_dir/none" \
        QUIT_WAIT_SECONDS=1 "$@" </dev/null 2>&1
}
set_running() { printf '4242 %s/Contents/MacOS/CotEditor\n' "$run_app" > "$run_dir/ps.txt"; : > "$run_dir/log"; }
set_running
refuse_rc=0; refuse="$(run_apps "$RIGZ" apps uninstall -k coteditor)" || refuse_rc=$?
if [[ "$refuse_rc" -eq 4 && "$refuse" == *"coteditor is running (PID 4242): quit it, or let rigz quit it: rigz apps uninstall -k coteditor -Q"* \
    && "$(cat "$run_dir/log")" != *"brew uninstall"* ]]; then
    ok "28. uninstall refuses a running app with exit 4 and names the -Q command"
else
    bad "28. running app refused" "rc=$refuse_rc $refuse / $(cat "$run_dir/log")"
fi
set_running
quit_rc=0; quit="$(run_apps "$RIGZ" apps uninstall -k coteditor -Q)" || quit_rc=$?
if [[ "$quit_rc" -eq 0 && "$(cat "$run_dir/log")" == *'osascript -e tell application id "com.coteditor.CotEditor" to quit'*"brew uninstall --cask coteditor"* ]]; then
    ok "29. uninstall -Q quits the app through AppleScript first, then uninstalls it"
else
    bad "29. -q quits first" "rc=$quit_rc $quit / $(cat "$run_dir/log")"
fi
set_running
dry="$(run_apps "$RIGZ" apps install -k coteditor -f -n)" || true
if [[ "$dry" == *"[dry-run] coteditor is running (PID 4242): the real run refuses unless -Q quits it first"* ]]; then
    ok "30. a dry run reports a running app instead of passing silently"
else
    bad "30. dry run running" "$dry"
fi
set_running
host_rc=0; host="$(RUN_HOST_PPID=4242 run_apps "$RIGZ" apps install -k coteditor -f -Q)" || host_rc=$?
if [[ "$host_rc" -eq 4 && "$host" == *"this shell runs inside it: run 'rigz apps install -k coteditor -f -Q' from another terminal app"* \
    && "$(cat "$run_dir/log")" != *osascript* ]]; then
    ok "31. an app that hosts this shell is never quit from inside itself, even with -Q"
else
    bad "31. host app" "rc=$host_rc $host / $(cat "$run_dir/log")"
fi
# 32. The update hook of apps leaves a running catalog cask out of the cask upgrade and upgrades the rest.
HOOK="$ROOT/tests/shell/run-hook.sh"
cat > "$run_dir/bin/brew" <<'STUB'
#!/usr/bin/env bash
echo "brew $*" >> "$RUN_LOG"
[[ "$*" == "outdated --cask --greedy --quiet" ]] && printf 'coteditor\nrectangle\n'
exit 0
STUB
set_running
upd="$(run_apps env HOME="$tmp_home" bash "$HOOK" update apps)" || true
if [[ "$upd" == *"Left out while running: coteditor (CotEditor.app). Quit them, then run: rigz update apps"* \
    && "$(cat "$run_dir/log")" == *"brew upgrade --formula --no-ask"* \
    && "$(cat "$run_dir/log")" == *"brew upgrade --cask --greedy --no-ask rectangle"* \
    && "$(cat "$run_dir/log")" != *"--no-ask coteditor"* && "$upd" == *"casks left out while running: coteditor"* ]]; then
    ok "32. the update hook of apps leaves a running catalog cask out of the upgrade and upgrades the rest"
else
    bad "32. update leaves running casks out" "$upd / $(cat "$run_dir/log")"
fi
# 33. RIGZ_APPS_AUTOCLOSE=1 quits the running cask, upgrades it with the rest and reopens it;
#     RIGZ_APPS_REOPEN=0 leaves it closed; an app that hosts this shell (an ancestor, or by bundle id inside tmux) stays open.
cat > "$run_dir/bin/open" <<'STUB'
#!/usr/bin/env bash
echo "open $*" >> "$RUN_LOG"
[[ -n "${RUN_NO_START:-}" ]] || printf '4343 %s/Contents/MacOS/CotEditor\n' "$RUN_APP" > "$RUN_PS"
STUB
chmod +x "$run_dir/bin/open"
run_ac() {
    set_running
    run_apps env -u __CFBundleIdentifier HOME="$tmp_home" OPEN_BIN="$run_dir/bin/open" RUN_APP="$run_app" "$@" || true
}
ac="$(run_ac RIGZ_APPS_AUTOCLOSE=1 bash "$HOOK" update apps)"; ac_log="$(cat "$run_dir/log")"
ac_keep="$(run_ac RIGZ_APPS_AUTOCLOSE=1 RIGZ_APPS_REOPEN=0 bash "$HOOK" update apps)"; ac_keep_log="$(cat "$run_dir/log")"
ac_host="$(run_ac RIGZ_APPS_AUTOCLOSE=1 RUN_HOST_PPID=4242 bash "$HOOK" update apps)"; ac_host_log="$(cat "$run_dir/log")"
ac_tmux="$(run_ac RIGZ_APPS_AUTOCLOSE=1 __CFBundleIdentifier=com.coteditor.CotEditor bash "$HOOK" update apps)"; ac_tmux_log="$(cat "$run_dir/log")"
ac_dead="$(run_ac RIGZ_APPS_AUTOCLOSE=1 RUN_NO_START=1 bash "$HOOK" update apps)"
if [[ "$ac_log" == *'osascript -e tell application id "com.coteditor.CotEditor" to quit'*"--no-ask coteditor rectangle"*"open -g "*"CotEditor.app"* \
    && "$ac" == *"Reopened coteditor"* && "$ac" != *"Left out"* \
    && "$ac_keep_log" == *"--no-ask coteditor rectangle"* && "$ac_keep_log" != *"open -g"* && "$ac_keep" == *"quit for the upgrade: coteditor"* \
    && "$ac_host" == *"this shell runs inside it: coteditor"* && "$ac_host_log" != *osascript* && "$ac_host_log" == *"--no-ask rectangle"* \
    && "$ac_tmux" == *"this shell runs inside it: coteditor"* && "$ac_tmux_log" != *osascript* \
    && "$ac_dead" == *"could not reopen coteditor after the upgrade"* ]]; then
    ok "33. the update hook with RIGZ_APPS_AUTOCLOSE=1 quits, upgrades and reopens a running cask, and spares the app that hosts this shell"
else
    bad "33. update with RIGZ_APPS_AUTOCLOSE=1" "$ac / $ac_log / keep: $ac_keep $ac_keep_log / host: $ac_host $ac_host_log / tmux: $ac_tmux / dead: $ac_dead"
fi
# 34. In a terminal, the hook with RIGZ_APPS_AUTOCLOSE=1 asks first; n leaves the app running and out of the upgrade.
#     util-linux script only: the BSD one takes the command as arguments.
if script --version 2>/dev/null | grep -i util-linux >/dev/null; then
    set_running
    ac_no="$(printf 'n\n' | PATH="$run_dir/bin:$PATH" PS_BIN="$run_dir/bin/ps" OSASCRIPT_BIN="$run_dir/bin/osascript" PLISTBUDDY_BIN="$run_dir/bin/plistbuddy" \
        RUN_PS="$run_dir/ps.txt" RUN_LOG="$run_dir/log" APPLICATIONS_DIR="$run_dir/Applications" USER_APPLICATIONS_DIR="$run_dir/none" HOME="$tmp_home" RIGZ_APPS_AUTOCLOSE=1 \
        env -u __CFBundleIdentifier script -qec "bash '$HOOK' update apps" /dev/null 2>&1 | tr -d '\r')" || true
    if [[ "$ac_no" == *"Quit them for the upgrade now?"*"Left out while running: coteditor"* && "$(cat "$run_dir/log")" != *osascript* \
        && "$(cat "$run_dir/log")" == *"--no-ask rectangle"* ]]; then
        ok "34. the update hook with RIGZ_APPS_AUTOCLOSE=1 asks in a terminal, and n leaves the app running"
    else
        bad "34. RIGZ_APPS_AUTOCLOSE=1 prompt" "$ac_no / $(cat "$run_dir/log")"
    fi
fi
# 35. An in-place edit during a run does not break it: the brew stub inserts lines at the top of
# the hook, which is the file that bash reads during the run.
edit_root="$tmp_home/edit-root"
mkdir -p "$edit_root/modules"
cp -R "$ROOT/modules/apps" "$edit_root/modules/"
cp -R "$ROOT/lib" "$edit_root/"
cat > "$run_dir/bin/brew" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == update ]]; then
    body="$(cat "$EDIT_TARGET")"
    { printf '#!/usr/bin/env bash\n'; printf ') broken line %s\n' {1..400}; printf '%s\n' "$body"; } > "$EDIT_TARGET"
fi
exit 0
STUB
edit_rc=0
edit_out="$(run_apps env HOME="$tmp_home" RIGZ_ROOT="$edit_root" EDIT_TARGET="$edit_root/modules/apps/hooks/update.sh" \
    bash "$HOOK" update apps)" || edit_rc=$?
if [[ "$edit_rc" -eq 0 && "$edit_out" == *"ok: the packages and the apps are up to date"* && "$edit_out" != *"syntax error"* ]] \
    && grep -q '^) broken line 400$' "$edit_root/modules/apps/hooks/update.sh"; then
    ok "35. an edit of the update hook during a run does not break the run"
else
    bad "35. the update hook edited during a run" "rc=$edit_rc $edit_out"
fi

printf "apps catalog tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
