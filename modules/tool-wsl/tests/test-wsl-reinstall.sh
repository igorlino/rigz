#!/usr/bin/env bash
# Unit tests for rigz tool wsl (-w, -B, -R, -W, check) and rigz tool omz -f. Hermetic: fake HOME, no network.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_linux; then
    printf "  ⏭ rigz tool wsl tests (skipped, needs Linux)\n"
    exit 0
fi
# Every case is about WSL2. The seam says so, so that the cases hold on Linux without a Windows
# host too, and none of them takes the path of plain Linux, which downloads fonts.
export RIGZ_PLATFORM_WSL=1
passed=0
failed=0
ok()  { printf "  ✔ %s\n" "$1"; passed=$((passed + 1)); }
bad() { printf "  ✘ %s\n%s\n" "$1" "$2"; failed=$((failed + 1)); }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME/.ssh" "$HOME/projects/app" "$HOME/.claude" "$tmp/win"
echo "key" > "$HOME/.ssh/id_ed25519"
echo "[user]" > "$HOME/.gitconfig"
echo "mem" > "$HOME/.claude/CLAUDE.md"
git -C "$HOME/projects/app" init -q
git -C "$HOME/projects/app" remote add origin "$tmp/origin.git"
git init -q --bare "$tmp/origin.git"
echo x > "$HOME/projects/app/dirty.txt"
export WIN_USER_HOME="$tmp/win"
# Keep -c off the network: the WSL release lookup reads this instead of the GitHub API.
export WSL_LATEST_VERSION=offline

# 1. -w creates .wslconfig on Win11, is idempotent, and never overwrites existing keys (CRLF safe)
export WIN_BUILD=22631 WSLCONFIG_PATH="$tmp/win/.wslconfig"
printf '[wsl2]\r\nmemory=8GB\r\n' > "$WSLCONFIG_PATH"
out1="$(bash "$ROOT/modules/tool-wsl/wsl.sh" -w 2>&1)"
out2="$(bash "$ROOT/modules/tool-wsl/wsl.sh" -w 2>&1)"
if grep -q 'memory=8GB' "$WSLCONFIG_PATH" && grep -q 'sparseVhd=true' "$WSLCONFIG_PATH" && grep -q 'autoMemoryReclaim=gradual' "$WSLCONFIG_PATH" \
    && [[ "$out1" == *"Added [experimental] sparseVhd=true"* && "$out2" != *"Added"* && "$(grep -c sparseVhd "$WSLCONFIG_PATH")" == 1 ]]; then
    ok "1. -w adds missing .wslconfig keys, keeps memory=8GB, and is idempotent"
else bad "1. -w .wslconfig" "$out1 | $out2 | $(cat "$WSLCONFIG_PATH")"; fi

# 2. Windows 10 build skips Win11-only keys
rm -f "$WSLCONFIG_PATH"
WIN_BUILD=19045 bash "$ROOT/modules/tool-wsl/wsl.sh" -w >/dev/null 2>&1
if grep -q 'localhostForwarding=true' "$WSLCONFIG_PATH" && ! grep -q 'sparseVhd' "$WSLCONFIG_PATH"; then
    ok "2. -w skips sparseVhd/autoMemoryReclaim on Windows 10"
else bad "2. win10 .wslconfig" "$(cat "$WSLCONFIG_PATH")"; fi

# 3. -c reports build, .wslconfig, and font posture
chk="$(WIN_BUILD=22631 bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
if [[ "$chk" == *"Windows 11"* && "$chk" == *".wslconfig"* && "$chk" == *"MesloLGS NF"* ]]; then ok "3. -c reports Windows build, .wslconfig, and font"
else bad "3. check posture" "$chk"; fi

# 4. -B archives home files + manifests and warns about the dirty repo
dest="$tmp/backup"
bout="$(bash "$ROOT/modules/tool-wsl/wsl.sh" -B -d "$dest" 2>&1)"
archive="$(find "$dest" -maxdepth 1 -name 'wtoolz-home-*.tar.gz' 2>/dev/null | sort | head -n1)"
listing="$(tar -tzf "$archive" 2>/dev/null || true)"
if [[ -n "$archive" && "$listing" == *".ssh/id_ed25519"* && "$listing" == *".gitconfig"* && "$listing" == *".wtoolz-backup/repos.tsv"* && "$bout" == *"projects/app has 1 uncommitted"* ]] \
    && cmp -s "$ROOT/bootstrap/bootstrap.ps1" "$dest/bootstrap.ps1"; then
    ok "4. -B archives ssh/git/agent files plus repo manifest and warns about uncommitted work"
else bad "4. backup" "$bout | $listing"; fi

# 5. -R restores into a fresh HOME and clones missing repos
rm -rf "$HOME/.ssh" "$HOME/.gitconfig" "$HOME/.claude" "$HOME/projects/app" "$HOME/.wtoolz-backup"
rout="$(bash "$ROOT/modules/tool-wsl/wsl.sh" -R "$archive" 2>&1)"
if [[ -f "$HOME/.ssh/id_ed25519" && "$(stat -c %a "$HOME/.ssh")" == 700 && "$(stat -c %a "$HOME/.ssh/id_ed25519")" == 600 && -f "$HOME/.claude/CLAUDE.md" && -d "$HOME/projects/app/.git" ]]; then
    ok "5. -R restores files, tightens ~/.ssh permissions, and clones missing repos"
else bad "5. restore" "$rout"; fi

# 6. -R rejects unknown file types; -f runs wsl.exe --export; full .tar imports via wsl.exe --import
stub="$tmp/stub"; mkdir -p "$stub"
cat > "$stub/wsl.exe" <<'STUB'
#!/usr/bin/env bash
echo "wsl.exe $*" >> "$WSL_STUB_LOG"
[[ "$1" == "--export" ]] && echo tar > "${3}"
exit 0
STUB
cat > "$stub/wslpath" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$2"
STUB
chmod +x "$stub/wsl.exe" "$stub/wslpath"
export WSL_STUB_LOG="$tmp/wsl.log"; : > "$WSL_STUB_LOG"
bad_out="$(bash "$ROOT/modules/tool-wsl/wsl.sh" -R "$tmp/nope.zip" 2>&1 || true)"
PATH="$stub:$PATH" WSL_DISTRO_NAME=Ubuntu bash "$ROOT/modules/tool-wsl/wsl.sh" -B -f -d "$dest" >/dev/null 2>&1
full_tar="$(find "$dest" -maxdepth 1 -name 'wtoolz-distro-*.tar' | sort | head -n1)"
PATH="$stub:$PATH" bash "$ROOT/modules/tool-wsl/wsl.sh" -R "$full_tar" -D Restored >/dev/null 2>&1
if [[ "$bad_out" == *"Backup file not found"* ]] && grep -q 'wsl.exe --export Ubuntu' "$WSL_STUB_LOG" && grep -q 'wsl.exe --import Restored' "$WSL_STUB_LOG"; then
    ok "6. -B -f exports the distro and -R <tar> -n imports it with wsl.exe"
else bad "6. full export/import" "$bad_out | $(cat "$WSL_STUB_LOG")"; fi

# 7. -W stages bootstrap.ps1 into the Windows temp dir
mkdir -p "$WIN_USER_HOME/AppData/Local/Temp"
# Stub gsudo so the test never elevates the real host.
cat > "$stub/gsudo.exe" <<'STUB'
#!/usr/bin/env bash
echo "gsudo.exe $*" >> "$WSL_STUB_LOG"
STUB
chmod +x "$stub/gsudo.exe"
# powershell.exe only has to be found: gsudo, which would start it, is the stand-in above.
# On Linux without a Windows host there is none, and the case would take the hint path.
printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/powershell.exe"
chmod +x "$stub/powershell.exe"
wout="$(GSUDO_BIN="$stub/gsudo.exe" PATH="$stub:$PATH" bash "$ROOT/modules/tool-wsl/wsl.sh" -W 2>&1 || true)"
if grep -q 'gsudo.exe powershell.exe -NoProfile -ExecutionPolicy Bypass -File' "$WSL_STUB_LOG" && [[ -f "$WIN_USER_HOME/AppData/Local/Temp/rigz-bootstrap.ps1" && "$wout" == *"Staged Windows bootstrap"* ]] \
    && cmp -s "$ROOT/bootstrap/bootstrap.ps1" "$WIN_USER_HOME/AppData/Local/Temp/rigz-bootstrap.ps1"; then
    ok "7. -W stages bootstrap/bootstrap.ps1 on the Windows host"
else bad "7. win-bootstrap" "$wout"; fi

# 8. omz -f installs MesloLGS NF into the Windows user font folder. The four faces come from
# rigz as pinned downloads; here a stand-in gives one file for each id.
fonts="$tmp/downloads"
mkdir -p "$fonts"
for id in meslo-regular meslo-bold meslo-italic meslo-bold-italic; do echo "font $id" > "$fonts/$id"; done
fout="$(PATH="$stub:$PATH" WSL_DISTRO_NAME=Ubuntu RIGZ_BIN="$ROOT/tests/shell/rigz-step.sh" RIGZ_TEST_DOWNLOADS="$fonts" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
font_dir="$WIN_USER_HOME/AppData/Local/Microsoft/Windows/Fonts"
if [[ "$(cat "$font_dir/MesloLGS NF Bold Italic.ttf" 2>/dev/null)" == "font meslo-bold-italic" && "$(cat "$font_dir/MesloLGS NF Regular.ttf" 2>/dev/null)" == "font meslo-regular" ]]; then ok "8. omz -f installs the four MesloLGS NF faces on the Windows host"
else bad "8. omz font" "$fout"; fi
# 8b. a face that rigz does not hand over (a failed download, a wrong sha256) is not installed
rm -f "$font_dir"/MesloLGS*.ttf "$fonts/meslo-bold"
fout="$(PATH="$stub:$PATH" WSL_DISTRO_NAME=Ubuntu RIGZ_BIN="$ROOT/tests/shell/rigz-step.sh" RIGZ_TEST_DOWNLOADS="$fonts" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
if [[ ! -e "$font_dir/MesloLGS NF Bold.ttf" && -f "$font_dir/MesloLGS NF Italic.ttf" && "$fout" == *"MesloLGS NF Bold.ttf was not downloaded"* ]]; then ok "8b. a face that fails its download is left out and reported"
else bad "8b. omz font without a download" "$fout"; fi

# 10. omz -f sets the Windows Terminal font in a JSONC settings.json, keeps a backup, and is idempotent
export WT_SETTINGS_PATH="$tmp/wt-settings.json"
cat > "$WT_SETTINGS_PATH" <<'JSON'
{
    // user comment
    "defaultProfile": "{abc}",
    "profiles": {
        "defaults": { "opacity": 80, },
        "list": [ { "name": "Ubuntu" }, ],
    },
}
JSON
t1="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
t2="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
if [[ "$(jq -r '.profiles.defaults.font.face' "$WT_SETTINGS_PATH")" == "MesloLGS NF" && "$(jq -r '.profiles.defaults.opacity' "$WT_SETTINGS_PATH")" == 80 \
    && -f "$WT_SETTINGS_PATH.wtoolz-bak" && "$t1" == *"default font set to MesloLGS NF"* && "$t2" == *"already MesloLGS NF"* ]]; then
    ok "10. omz -f sets the Windows Terminal default font from JSONC settings, with backup and idempotence"
else bad "10. terminal font" "$t1 | $t2"; fi

# 11. A different existing font is kept unless OMZ_FORCE_TERMINAL_FONT=1
jq '.profiles.defaults.font.face = "Cascadia Mono"' "$WT_SETTINGS_PATH" > "$tmp/wt.new" && mv "$tmp/wt.new" "$WT_SETTINGS_PATH"
k1="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
face_kept="$(jq -r '.profiles.defaults.font.face' "$WT_SETTINGS_PATH")"
PATH="$stub:$PATH" OMZ_FORCE_TERMINAL_FONT=1 bash "$ROOT/modules/tool-omz/omz.sh" -f >/dev/null 2>&1 || true
if [[ "$face_kept" == "Cascadia Mono" && "$k1" == *"Cascadia Mono"* && "$(jq -r '.profiles.defaults.font.face' "$WT_SETTINGS_PATH")" == "MesloLGS NF" ]]; then
    ok "11. omz -f keeps a user-chosen terminal font unless OMZ_FORCE_TERMINAL_FONT=1"
else bad "11. terminal font keep/force" "$k1 | $face_kept"; fi

# 11b. The Windows disk below /mnt/c refuses a change of the times or the mode of a file. A python3
# that refuses both stands in for it: the edit must pass, and the backup must hold the old content.
real_python="$(command -v python3)"
deny="$tmp/deny"; mkdir -p "$deny"
cat > "$deny/python3" <<STUB
#!/usr/bin/env bash
# Called as: python3 -I <script> <args...>
shift
exec "$real_python" -I -c '
import os, runpy, sys
def refuse(*args, **kwargs):
    raise PermissionError(1, "Operation not permitted", str(args[0]))
os.utime = os.chmod = refuse
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
' "\$@"
STUB
chmod +x "$deny/python3"
WT_SETTINGS_PATH="$tmp/wt-drvfs.json"
printf '{\n    // mine\n    "profiles": { "defaults": {} }\n}\n' > "$WT_SETTINGS_PATH"
m1="$(PATH="$deny:$stub:$PATH" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
if [[ "$m1" == *"default font set to MesloLGS NF"* && "$(jq -r '.profiles.defaults.font.face' "$WT_SETTINGS_PATH")" == "MesloLGS NF" ]] \
    && grep -q '// mine' "$WT_SETTINGS_PATH.wtoolz-bak"; then
    ok "11b. the terminal font is set where the folder refuses a change of metadata, and the backup holds the content"
else bad "11b. terminal font on a disk that refuses metadata" "$m1"; fi

# 11c. A file that cannot be edited is told in one line, without a traceback
printf '{ "profiles": \n' > "$WT_SETTINGS_PATH"
m2="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-omz/omz.sh" -f 2>&1 || true)"
m2_line="$(grep -c 'Could not edit' <<<"$m2" || true)"
if [[ "$m2_line" -eq 1 && "$m2" == *"Could not edit $WT_SETTINGS_PATH: the file is not JSON"* && "$m2" != *"Traceback"* && "$m2" != *'File "'* ]]; then
    ok "11c. a settings.json that cannot be edited is told in one line"
else bad "11c. failed edit of the terminal settings" "$m2"; fi
export WT_SETTINGS_PATH="$tmp/wt-settings.json"

# 12. rigz tool docker -c / -a / idempotence on both settings formats (Docker Desktop reported stopped)
cat > "$stub/tasklist.exe" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_TASKLIST:-}"
# A long tail after the match overflows the pipe buffer, like a real Windows process list.
[[ -n "${STUB_TASKLIST_PAD:-}" ]] && yes 'Other.exe                     1 Console      1     1.000 K' | head -n "$STUB_TASKLIST_PAD"
exit 0
STUB
cat > "$stub/docker" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == "context" ]] && { echo desktop-linux; exit 0; }
[[ "${STUB_DOCKER_DOWN:-0}" == 1 ]] && exit 1
exit 0
STUB
chmod +x "$stub/tasklist.exe" "$stub/docker"
export WSL_DISTRO_NAME=Ubuntu-test
mkdir -p "$tmp/dk"
echo '{"EnableIntegrationWithDefaultWslDistros": false, "IntegratedWslDistros": ["Other"]}' > "$tmp/dk/settings-store.json"
export DOCKER_SETTINGS_PATH="$tmp/dk/settings-store.json"
d0="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -c 2>&1 || true)"
d1="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -a 2>&1)"
d2="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -a 2>&1)"
d3="$(PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -c 2>&1)"
if [[ "$d0" == *"not an integrated WSL distro"* && "$d1" == *"Added Ubuntu-test"* && "$d2" == *"already integrated"* && "$d3" == *"Settings list Ubuntu-test"* && "$d3" == *"daemon reachable"* \
    && "$(jq -c '.IntegratedWslDistros' "$DOCKER_SETTINGS_PATH")" == '["Other","Ubuntu-test"]' && -f "$DOCKER_SETTINGS_PATH.wtoolz-bak" ]]; then
    ok "12. rigz tool docker -c/-a enables WSL integration idempotently, preserving other distros and a backup"
else bad "12. docker integration" "$d0 | $d1 | $d2 | $d3"; fi
echo '{"integratedWslDistros": []}' > "$tmp/dk/settings.json"
DOCKER_SETTINGS_PATH="$tmp/dk/settings.json" PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -a >/dev/null 2>&1
if [[ "$(jq -c '.integratedWslDistros' "$tmp/dk/settings.json")" == '["Ubuntu-test"]' ]]; then ok "12b. rigz tool docker -a handles the legacy camelCase settings.json"
else bad "12b. legacy docker settings" "$(cat "$tmp/dk/settings.json")"; fi

# 13. Running Docker Desktop blocks -a without --restart and the daemon-down state is reported
echo '{"IntegratedWslDistros": []}' > "$DOCKER_SETTINGS_PATH"
r1="$(STUB_TASKLIST='Docker Desktop.exe  1234 Console' PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -a 2>&1 || true)"
r2="$(STUB_DOCKER_DOWN=1 PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -c 2>&1 || true)"
if [[ "$r1" == *"quit it first or pass --restart"* && "$(jq -c '.IntegratedWslDistros' "$DOCKER_SETTINGS_PATH")" == '[]' && "$r2" == *"daemon not reachable"* ]]; then
    ok "13. rigz tool docker -a refuses while Docker Desktop runs; -c reports an unreachable daemon"
else bad "13. docker running/down" "$r1 | $r2"; fi
r3="$(STUB_TASKLIST='Docker Desktop.exe  1234 Console' STUB_TASKLIST_PAD=20000 PATH="$stub:$PATH" bash "$ROOT/modules/tool-docker/docker.sh" -a 2>&1 || true)"
if [[ "$r3" == *"quit it first or pass --restart"* ]]; then
    ok "13b. rigz tool docker detects Docker Desktop at the top of a long process list (no pipefail SIGPIPE)"
else bad "13b. docker long tasklist" "$r3"; fi

# 14. rigz tool op -c diagnoses the 1Password app and SSH agent on WSL (all host binaries stubbed)
cat > "$stub/op" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == "--version" ]] && { echo 2.41.1; exit 0; }
[[ "$1" == "account" ]] && printf 'URL EMAIL USER ID\nmy.1password.com a@b.c ABC123\n'
exit 0
STUB
cat > "$stub/ssh-add.exe" <<'STUB'
#!/usr/bin/env bash
echo "Error connecting to agent: No such file or directory"; exit 2
STUB
chmod +x "$stub/op" "$stub/ssh-add.exe"
o1="$(STUB_TASKLIST='1Password.exe  99 Console' PATH="$stub:$PATH" bash "$ROOT/modules/tool-op/op.sh" -c 2>&1 || true)"
o2="$(STUB_TASKLIST='' PATH="$stub:$PATH" bash "$ROOT/modules/tool-op/op.sh" -c 2>&1 || true)"
if [[ "$o1" == *"1Password desktop app:  running"* && "$o1" == *"SSH agent (Windows):    not reachable"* && "$o1" == *"Use the SSH agent"* && "$o2" == *"not running"* ]]; then
    ok "14. rigz tool op -c reports 1Password app and Windows SSH agent state with the exact fix"
else bad "14. op diagnosis" "$o1 | $o2"; fi
o3="$(STUB_TASKLIST='1Password.exe  99 Console' STUB_TASKLIST_PAD=20000 PATH="$stub:$PATH" bash "$ROOT/modules/tool-op/op.sh" -c 2>&1 || true)"
if [[ "$o3" == *"1Password desktop app:  running"* ]]; then
    ok "14b. rigz tool op -c detects 1Password at the top of a long process list (no pipefail SIGPIPE)"
else bad "14b. op long tasklist" "$o3"; fi

# 15. -c compares the installed WSL with the latest release (UTF-16 wsl.exe output, inbox WSL, offline)
wv="$tmp/wslver"; mkdir -p "$wv"
cat > "$wv/wsl.exe" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == "--version" ]] || exit 0
[[ "${STUB_WSL_INBOX:-0}" == 1 ]] && { echo "Invalid command line option: --version"; exit 1; }
printf 'WSL-Version: 3.0.4.0\r\nKernelversion: 6.18.58.1-1\r\n' | iconv -f UTF-8 -t UTF-16LE
STUB
chmod +x "$wv/wsl.exe"
v1="$(PATH="$wv:$PATH" WSL_LATEST_VERSION='3.0.5 3.1.0' bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
v2="$(PATH="$wv:$PATH" WSL_LATEST_VERSION='3.0.4' bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
v3="$(PATH="$wv:$PATH" STUB_WSL_INBOX=1 bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
v4="$(PATH="$wv:$PATH" bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
if [[ "$v1" == *"3.0.4 (3.0.5 available; run from Windows: wsl --update, then wsl --shutdown; pre-release 3.1.0"* \
    && "$v2" == *"3.0.4 (latest stable)"* && "$v3" == *"inbox WSL, no --version"* && "$v4" == *"3.0.4 (latest unknown, offline)"* ]]; then
    ok "15. -c reports an outdated WSL, the current one, the inbox WSL, and an offline lookup"
else bad "15. wsl version" "$(grep 'WSL version' <<<"$v1$v2$v3$v4")"; fi

# 16. -c reports the Landlock ABI that limits the Homebrew sandbox
l1="$(LANDLOCK_ABI=7 bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
l2="$(LANDLOCK_ABI=10 bash "$ROOT/modules/tool-wsl/wsl.sh" -c 2>&1 || true)"
if [[ "$l1" == *"Landlock ABI (Homebrew build sandbox):"*"7 (10+ blocks UDP too"* && "$l2" == *"sandbox):                 10"* && "$l2" != *"10+ blocks"* ]]; then
    ok "16. -c reports the Landlock ABI and flags one below 10"
else bad "16. landlock abi" "$(grep Landlock <<<"$l1$l2")"; fi

# 9. bootstrap.ps1 is present, idempotence markers and manual steps are in place
if grep -q 'Enable-WindowsOptionalFeature' "$ROOT/bootstrap/bootstrap.ps1" && grep -q 'Integrate with 1Password CLI' "$ROOT/bootstrap/bootstrap.ps1" && grep -q 'WSL integration' "$ROOT/bootstrap/bootstrap.ps1" \
    && grep -q 'Resolve-UbuntuLts' "$ROOT/bootstrap/bootstrap.ps1" && grep -q 'CurrentVersion\\RunOnce' "$ROOT/bootstrap/bootstrap.ps1" \
    && ! grep -q "Distro = 'Ubuntu-24.04'" "$ROOT/bootstrap/bootstrap.ps1" && ! grep -q 'then: rigz tool wsl -b' "$ROOT/bootstrap/bootstrap.ps1"; then
    ok "9. bootstrap.ps1 enables WSL features and lists the manual 1Password/Docker steps"
else bad "9. bootstrap.ps1 content" ""; fi

# 9b. Its last steps are those of rigz: the bootstrap of a release inside Ubuntu, after a check of
# its sha256, and no step of the old tool (a clone of a repository, a recipe of just).
ps1="$(cat "$ROOT/bootstrap/bootstrap.ps1")"
if [[ "$ps1" == *'releases/download/v$v/bootstrap.sh'* && "$ps1" == *'sha256sum -c --ignore-missing "rigz-$v-checksums.txt"'* && "$ps1" == *'bash bootstrap.sh'* \
    && "$ps1" == *'rigz doctor'* && "$ps1" == *'rigz apps install'* && "$ps1" == *'[switch]$Plan'* \
    && "$ps1" != *wtoolz* && "$ps1" != *'git clone'* && "$ps1" != *'just setup'* && "$ps1" != *'modules/'*'.sh -b'* ]]; then
    ok "9b. bootstrap.ps1 ends with the bootstrap of a release of rigz, and names no step of the old tool"
else bad "9b. bootstrap.ps1 steps" "$(grep -n -i 'wtoolz\|git clone\|just setup' "$ROOT/bootstrap/bootstrap.ps1" | head -n 5)"; fi

# 9c. Each option of rigz that the steps name is one that the command has.
missing=""
grep -q -- '-R, --restore' "$ROOT/modules/tool-wsl/wsl.sh" && grep -q -- '-B, --backup' "$ROOT/modules/tool-wsl/wsl.sh" && grep -q -- '-w, --wslconfig' "$ROOT/modules/tool-wsl/wsl.sh" || missing+=" tool-wsl"
grep -q -- '-a, --apply' "$ROOT/modules/tool-docker/docker.sh" || missing+=" tool-docker"
grep -q -- '-n|--dry-run' "$ROOT/bootstrap/bootstrap.sh" && grep -q -- '-o|--overlay' "$ROOT/bootstrap/bootstrap.sh" || missing+=" bootstrap.sh"
if [[ -z "$missing" ]]; then ok "9c. the options that bootstrap.ps1 names exist"; else bad "9c. an option that bootstrap.ps1 names is gone" "$missing"; fi

printf "wsl-reinstall unit tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
