#!/usr/bin/env bash
# Unit tests for rigz tool phone. Hermetic: a stub rclone and a stub op record what they receive,
# the phone probe and the drive-mount check are canned, and every path lives in a temp dir.
# No phone, no 1Password and no real rclone are touched.
# This file is carried unchanged to the sibling repositories: what depends on the operating
# system (drive letters, mounted volumes) is tested in tests/shell/test-phone-platform.sh.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
SCRIPT="$ROOT/modules/tool-phone/phone.sh"
passed=0
failed=0
ok()  { printf "  ✔ %s\n" "$1"; passed=$((passed + 1)); }
bad() { printf "  ✘ %s\n%s\n" "$1" "${2:-}"; failed=$((failed + 1)); }
check() { # check <description> <0 when it holds> [detail]
    if [[ "$2" -eq 0 ]]; then ok "$1"; else bad "$1" "${3:-}"; fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
stub="$tmp/stub"
dest="$tmp/dest folder"
mkdir -p "$stub" "$dest" "$tmp/state"

SECRET_USER="user-9f3a"
SECRET_PASS="PW-do-not-leak-7781"

# Stub rclone: logs its arguments and its RCLONE_SFTP_* environment, and answers each verb
# from files the test prepares. sleep.txt makes a real transfer last that many seconds
# (it then ends with exit 0, or by the signal that stops it); gone-on-copy.txt makes the phone
# stop answering at the moment the real transfer starts.
cat > "$stub/rclone" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/argv.log"
env | grep '^RCLONE_SFTP_' | LC_ALL=C sort > "$STUB_DIR/env.log" || true
logfile=""
dry=0
prev=""
for a in "$@"; do
    [[ "$prev" == "--log-file" ]] && logfile="$a"
    [[ "$a" == "--dry-run" ]] && dry=1
    prev="$a"
done
case "$1" in
    version) echo "rclone v1.76.1" ;;
    obscure) cat >/dev/null; echo "OBSCURED-TOKEN" ;;
    size) cat "$STUB_DIR/size.json" 2>/dev/null || echo '{"count":3,"bytes":6000}' ;;
    check) cat "$STUB_DIR/check.txt" 2>/dev/null || true ;;
    copy|sync)
        if [[ "$dry" -eq 1 ]]; then
            cat "$STUB_DIR/dry.log" > "$logfile" 2>/dev/null || true
            exit "$(cat "$STUB_DIR/dry.rc" 2>/dev/null || echo 0)"
        fi
        cat "$STUB_DIR/real.log" > "$logfile" 2>/dev/null || true
        if [[ -e "$STUB_DIR/gone-on-copy.txt" ]]; then touch "$STUB_DIR/phone-gone"; fi
        if [[ -e "$STUB_DIR/sleep.txt" ]]; then
            # exec: the sleep is this process, so stopping "rclone" leaves no child that
            # would keep the profile lock open.
            echo "$$" > "$STUB_DIR/rclone.pid"
            exec sleep "$(cat "$STUB_DIR/sleep.txt")"
        fi
        exit "$(cat "$STUB_DIR/real.rc" 2>/dev/null || echo 0)"
        ;;
esac
exit 0
STUB

# Stub op: answers whoami and read; STUB_OP_FAIL=1 makes every read fail, STUB_OP_SLEEP delays it.
cat > "$stub/op" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/op.log"
case "$1" in
    read)
        sleep "${STUB_OP_SLEEP:-0}"
        [[ "${STUB_OP_FAIL:-0}" == "1" ]] && exit 1
        case "$*" in
            *username*) printf '%s' "$STUB_SECRET_USER" ;;
            *password*) printf '%s' "$STUB_SECRET_PASS" ;;
        esac
        ;;
esac
exit 0
STUB
# Stub ssh-keyscan: banner lines like the real one, then one key line.
printf '%s\n' '#!/usr/bin/env bash' 'echo "# 192.0.2.10:2222 SSH-2.0-Some Server"' \
    'echo "[192.0.2.10]:2222 ecdsa-sha2-nistp256 AAAAkeydata"' 'echo "# 192.0.2.10:2222 SSH-2.0-Some Server"' > "$stub/ssh-keyscan"
printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/yes-cmd"
printf '#!/usr/bin/env bash\nexit 1\n' > "$stub/no-cmd"
# The phone answers until the file "phone-gone" exists.
printf '#!/usr/bin/env bash\n[[ ! -e "$STUB_DIR/phone-gone" ]]\n' > "$stub/probe-cmd"
chmod +x "$stub/rclone" "$stub/op" "$stub/ssh-keyscan" "$stub/yes-cmd" "$stub/no-cmd" "$stub/probe-cmd"

profiles="$tmp/phones.json"
write_profile() { # write_profile <remote> <dest>
    jq -n --arg remote "$1" --arg dest "$2" '{pixel: {host: "192.0.2.10", port: 2222, remote: $remote, dest: $dest,
        opUser: "op://Vault/Item/username", opPass: "op://Vault/Item/password", opAccount: "example.1password.com", transfers: 2,
        hostKeys: "ecdsa-sha2-nistp256 AAAApinned"}}' > "$profiles"
}

reset_stub() {
    rm -f "$stub"/*.log "$stub"/*.json "$stub"/*.txt "$stub"/*.rc "$stub"/*.pid "$stub/phone-gone"
    : > "$stub/argv.log"
    printf '%s\n' \
        '{"level":"notice","msg":"Skipped copy as --dry-run is set","skipped":"copy","size":3000,"object":"a.jpg"}' \
        '{"level":"notice","msg":"Skipped copy as --dry-run is set","skipped":"copy","size":2000,"object":"b.mp4"}' > "$stub/dry.log"
    printf '%s\n' \
        '{"level":"info","msg":"Copied (new)","size":3000,"object":"a.jpg"}' \
        '{"level":"info","msg":"Copied (replaced existing)","size":2000,"object":"b.mp4"}' > "$stub/real.log"
}

# run [VAR=value ...] -- <phone.sh args>  -> sets out (stdout), err (stderr), all (both), rc
run() {
    local envs=()
    while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
    shift
    rc=0
    out="$(env PATH="$stub:$PATH" STUB_DIR="$stub" STUB_SECRET_USER="$SECRET_USER" STUB_SECRET_PASS="$SECRET_PASS" \
        RIGZ_PHONE_PROFILES="$profiles" RIGZ_PHONE_STATE_DIR="$tmp/state" RIGZ_PHONE_RCLONE="$stub/rclone" \
        RIGZ_PHONE_PROBE_CMD="$stub/probe-cmd" RIGZ_PHONE_MOUNT_CHECK_CMD="$stub/yes-cmd" \
        RIGZ_PHONE_WATCH_INTERVAL=1 OP_ACCOUNT_FULL= OP_ACCOUNT= ${envs[@]+"${envs[@]}"} bash "$SCRIPT" "$@" 2>"$tmp/stderr.txt")" || rc=$?
    err="$(cat "$tmp/stderr.txt")"
    all="$out"$'\n'"$err"
}
argv() { cat "$stub/argv.log"; }
transfer_line() { grep -E '^(copy|sync) ' "$stub/argv.log" | tail -1 || true; }
# json_is <jq filter>: stdout is exactly one line, a JSON object for which the filter holds.
json_is() {
    [[ "$(grep -c . <<<"$out")" -eq 1 ]] && jq -e "$1" >/dev/null 2>&1 <<<"$out"
}
holds() { if "$@"; then echo 0; else echo 1; fi; }

echo "phone: preview and apply"
write_profile "DCIM/Camera" "$dest"
reset_stub
run --
line="$(transfer_line)"
check "1. a run without --apply is a preview: rclone gets --dry-run" "$(if [[ "$rc" -eq 0 && "$line" == copy\ * && "$line" == *"--dry-run"* && "$out" == *"Preview only"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $line / $all"
check "2. the preview names the files and the size" "$(if [[ "$out" == *"2 file(s), 4.9K"* && "$out" == *"a.jpg"* ]]; then echo 0; else echo 1; fi)" "$out"
check "3. copy compares by size and never passes --ignore-existing" "$(if [[ "$line" == *"--size-only"* && "$line" != *"--ignore-existing"* ]]; then echo 0; else echo 1; fi)" "$line"
check "4. the tuned settings are passed (timeouts, transfers, no config file)" "$(if [[ "$line" == *"--contimeout 60s --timeout 60s"* && "$line" == *"--transfers 2"* && "$line" == *"--config"* ]]; then echo 0; else echo 1; fi)" "$line"
check "5. the source is the profile folder, and a destination with a space stays one argument" "$(if [[ "$line" == "copy :sftp:DCIM/Camera $dest --size-only"* ]]; then echo 0; else echo 1; fi)" "$line"
check "6. Android trash and pending files are left out by default" "$(if [[ "$line" == *"--exclude .trashed-* --exclude .pending-*"* ]]; then echo 0; else echo 1; fi)" "$line"

reset_stub
run -- --apply
line="$(transfer_line)"
check "7. --apply previews first, then runs for real, with a stats line every 30 s for the log" \
    "$(if [[ "$rc" -eq 0 && "$(grep -c '^copy ' "$stub/argv.log")" -eq 2 && "$line" != *"--dry-run"* && "$line" == *"--stats 30s"* && "$out" == *"Copied 2 of 2 file(s), 4.9K"* && "$out" == *"Done"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $line / $all"
check "8. the run names its live log, and the log is kept there" "$(if [[ "$out" == *"$tmp/state/pixel-rclone.log"* && -s "$tmp/state/pixel-rclone.log" ]]; then echo 0; else echo 1; fi)" "$out"

reset_stub
: > "$stub/dry.log"
run -- --apply
check "9. --apply with nothing to copy says so and starts no transfer" "$(if [[ "$rc" -eq 0 && "$out" == *"Nothing to do"* && "$(grep -c '^copy ' "$stub/argv.log")" -eq 1 ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

# A list far over the 64 KB pipe buffer: naming ten files must not end the run with SIGPIPE.
reset_stub
for i in $(seq 1 3000); do
    printf '{"level":"notice","msg":"Skipped copy as --dry-run is set","skipped":"copy","size":1000,"object":"PXL_20260101_%06d.RAW-02.ORIGINAL.dng"}\n' "$i"
done > "$stub/dry.log"
run --
check "10. a preview of thousands of files names ten, counts all, and exits 0" \
    "$(if [[ "$rc" -eq 0 && "$out" == *"3000 file(s)"* && "$out" == *"and 2990 more"* && "$out" == *"Preview only"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $(tail -3 <<<"$all")"

jq '.pixel.exclude = []' "$profiles" > "$profiles.tmp" && mv "$profiles.tmp" "$profiles"
reset_stub
run --
check "11. an empty exclude list in the profile copies everything" "$(if [[ "$(transfer_line)" != *"--exclude"* ]]; then echo 0; else echo 1; fi)" "$(transfer_line)"
jq '.pixel.exclude = "*.tmp"' "$profiles" > "$profiles.tmp" && mv "$profiles.tmp" "$profiles"
reset_stub
run --
check "12. an exclude that is not a list is refused, not silently dropped" "$(if [[ "$rc" -eq 2 && "$err" == *"must be a list"* && -z "$(transfer_line)" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

echo "phone: the login never leaks"
write_profile "DCIM/Camera" "$dest"
reset_stub
run -- --apply
all_seen="$(argv; cat "$stub/op.log"; printf '%s' "$all"; cat "$tmp/state/runs.log" "$tmp/state/pixel-rclone.log" 2>/dev/null || true)"
check "13. the password is in no argument, output or log" "$(if [[ "$all_seen" != *"$SECRET_PASS"* ]]; then echo 0; else echo 1; fi)" "leaked"
check "14. the user name is in no rclone argument" "$(if [[ "$(argv)" != *"$SECRET_USER"* ]]; then echo 0; else echo 1; fi)" "$(argv)"
envlog="$(cat "$stub/env.log")"
check "15. rclone gets the login through its environment, the password obscured" \
    "$(if [[ "$envlog" == *"RCLONE_SFTP_PASS=OBSCURED-TOKEN"* && "$envlog" == *"RCLONE_SFTP_USER=$SECRET_USER"* && "$envlog" == *"RCLONE_SFTP_HOST=192.0.2.10"* && "$envlog" == *"RCLONE_SFTP_PORT=2222"* ]]; then echo 0; else echo 1; fi)" "$envlog"
check "16. no remote shell and no remote checksums are used" "$(if [[ "$envlog" == *"RCLONE_SFTP_SHELL_TYPE=none"* && "$envlog" == *"RCLONE_SFTP_DISABLE_HASHCHECK=true"* ]]; then echo 0; else echo 1; fi)" "$envlog"
check "17. the 1Password account of the profile is used" "$(holds grep -q -- '--account example.1password.com' "$stub/op.log")" "$(cat "$stub/op.log")"
check "18. a pinned host key is handed to rclone, and the no-check setting is not" \
    "$(if [[ "$envlog" == *"RCLONE_SFTP_HOST_KEYS=ecdsa-sha2-nistp256 AAAApinned"* && "$envlog" != *"KNOWN_HOSTS_FILE"* && "$all" != *"not pinned"* ]]; then echo 0; else echo 1; fi)" "$envlog"
jq 'del(.pixel.hostKeys)' "$profiles" > "$profiles.tmp" && mv "$profiles.tmp" "$profiles"
reset_stub
run --
check "19. a transfer without a pinned host key says that the phone is not verified" "$(if [[ "$out" == *"not pinned"* && "$out" == *"--pin"* ]]; then echo 0; else echo 1; fi)" "$out"

echo "phone: mirror"
write_profile "DCIM/Camera" "$dest"
reset_stub
run -- --mirror --apply
check "20. --mirror --apply without --allow-delete is refused before rclone runs" "$(if [[ "$rc" -eq 2 && "$err" == *"--allow-delete"* && -z "$(argv)" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all / $(argv)"

reset_stub
echo '{"count":0,"bytes":0}' > "$stub/size.json"
run -- --mirror --apply --allow-delete
check "21. a mirror of a phone that lists no files is refused" "$(if [[ "$rc" -eq 1 && "$err" == *"lists no files"* && -z "$(transfer_line)" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

reset_stub
touch "$dest/keep1.jpg" "$dest/keep2.jpg" "$dest/keep3.jpg"
printf '%s\n' \
    '{"level":"notice","msg":"Skipped delete as --dry-run is set","skipped":"delete","size":4,"object":"keep1.jpg"}' \
    '{"level":"notice","msg":"Skipped delete as --dry-run is set","skipped":"delete","size":4,"object":"keep2.jpg"}' > "$stub/dry.log"
run -- --mirror
check "22. a mirror preview over the limit still lists the deletions, says --force is needed, and exits 0" \
    "$(if [[ "$rc" -eq 0 && "$out" == *"To delete here: 2 file(s) of 3"* && "$out" == *"keep1.jpg"* && "$out" == *"also needs --force"* && "$(transfer_line)" == *"--dry-run"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
run -- --mirror --apply --allow-delete
check "23. a mirror that would delete more than half of the local files is refused without --force" \
    "$(if [[ "$rc" -eq 1 && "$err" == *"would delete 2 of 3"* && "$(transfer_line)" == *"--dry-run"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

printf '%s\n' '{"level":"info","msg":"Deleted","object":"keep1.jpg"}' '{"level":"info","msg":"Deleted","object":"keep2.jpg"}' > "$stub/real.log"
: > "$stub/argv.log"
run -- --mirror --apply --allow-delete --force
line="$(transfer_line)"
check "24. with --force the mirror runs and may delete only what the preview announced" \
    "$(if [[ "$rc" -eq 0 && "$line" == sync\ * && "$line" == *"--max-delete 2"* && "$line" != *"--dry-run"* && "$out" == *"deleted 2 here"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $line / $all"
rm -f "$dest"/keep*.jpg

echo "phone: refused profiles, options and destinations"
reset_stub
for remote in "" "/" "//"; do
    write_profile "$remote" "$dest"
    run --
    check "25. an empty or root folder on the phone is refused ('$remote')" "$(if [[ "$rc" -eq 2 && "$err" == *"storage root"* && -z "$(argv)" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
done

two_profiles() { # two_profiles <dest a> <dest b>
    jq -n --arg a "$1" --arg b "$2" '{a: {host: "192.0.2.10", remote: "DCIM/Camera", dest: $a, opUser: "op://V/I/username", opPass: "op://V/I/password"},
        b: {host: "192.0.2.11", remote: "DCIM/Camera", dest: $b, opUser: "op://V/I/username", opPass: "op://V/I/password"}}' > "$profiles"
}
two_profiles "$dest" "$dest/"
run -- -p a
check "26. two profiles that share one destination are refused" "$(if [[ "$rc" -eq 2 && "$err" == *"share a destination"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
two_profiles "$dest" "$dest/other phone"
run -- -p a
check "27. a destination inside the destination of another profile is refused" "$(if [[ "$rc" -eq 2 && "$err" == *"share a destination"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
two_profiles "$dest" "$dest-2"
run --
check "28. several profiles need -n, and the names are listed" "$(if [[ "$rc" -eq 2 && "$err" == *"a, b"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
echo '{"pixel": "not an object"}' > "$profiles"
run --
check "29. a profile that is not an object is refused with a message" "$(if [[ "$rc" -eq 2 && "$err" == *"not a JSON object of profile objects"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

write_profile "DCIM/Camera" "$dest"
reset_stub
run -- --dest "$tmp/elsewhere" --apply
check "32. an --add option on a run is refused: the run would use the profile and ignore it" "$(if [[ "$rc" -eq 2 && "$err" == *"--dest only works with --add"* && -z "$(argv)" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
run -- --bogus
check "33. an unknown option exits 2" "$(if [[ "$rc" -eq 2 && "$err" == *"Unknown argument: --bogus"* ]]; then echo 0; else echo 1; fi)" "rc=$rc"

run RIGZ_PHONE_FREE_BYTES=1000 --
check "34. a preview warns when the files do not fit on the destination" "$(if [[ "$rc" -eq 0 && "$out" == *"Not enough space: 4.9K to copy, 1000B free"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
reset_stub
run RIGZ_PHONE_FREE_BYTES=1000 -- --apply
check "35. --apply refuses to start when the files do not fit" "$(if [[ "$rc" -eq 1 && "$err" == *"Not enough space"* && "$(grep -c '^copy ' "$stub/argv.log")" -eq 1 ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

# A df whose file system and mount point both hold spaces, as on macOS.
printf '%s\n' '#!/usr/bin/env bash' \
    "printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on' '//u@nas/My Share 2000 1000 1 50% /Volumes/My Disk'" > "$stub/df"
chmod +x "$stub/df"
reset_stub
run --
rm -f "$stub/df"
check "84. the free space is read from df when the mount point holds spaces" "$(if [[ "$rc" -eq 0 && "$out" == *"Not enough space: 4.9K to copy, 1.0K free"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

echo "phone: phone, login and rclone failures"
reset_stub
run RIGZ_PHONE_PROBE_CMD="$stub/no-cmd" --
check "36. a phone that does not answer exits 4 before 1Password is asked" "$(if [[ "$rc" -eq 4 && "$err" == *"does not answer"* && ! -s "$stub/op.log" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
run STUB_OP_FAIL=1 --
check "37. a failed 1Password read exits 3, asks only once, and rclone does not transfer" \
    "$(if [[ "$rc" -eq 3 && "$err" == *"Could not read the login from 1Password"* && -z "$(transfer_line)" && "$(grep -c '^read ' "$stub/op.log")" -eq 1 ]]; then echo 0; else echo 1; fi)" "rc=$rc $all / $(cat "$stub/op.log")"
run RIGZ_PHONE_RCLONE="$tmp/no-such-rclone" --
check "38. a missing rclone fails with the install hint" "$(if [[ "$rc" -eq 1 && "$err" == *"brew install rclone"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

reset_stub
printf '%s\n' '{"level":"critical","msg":"Failed to create file system: couldn'"'"'t connect SSH: ssh: handshake failed: ssh: unable to authenticate, attempted methods [none password]"}' > "$stub/dry.log"
echo 1 > "$stub/dry.rc"
run --
check "39. a login the phone refuses exits 3" "$(if [[ "$rc" -eq 3 && "$err" == *"refused the login"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
printf '%s\n' '{"level":"critical","msg":"Failed to create file system: couldn'"'"'t connect SSH: dial tcp 192.0.2.10:2222: connect: connection refused"}' > "$stub/dry.log"
run --
check "40. a connection that fails during the listing exits 4" "$(if [[ "$rc" -eq 4 ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
printf '%s\n' '{"level":"critical","msg":"Failed to create file system: couldn'"'"'t connect SSH: ssh: handshake failed: host key mismatch: the server presented another key than the pinned one"}' > "$stub/dry.log"
run --
check "41. another host key than the pinned one exits 4 and does not tell to re-pin blindly" \
    "$(if [[ "$rc" -eq 4 && "$err" == *"another SSH host key"* && "$err" == *"Confirm that on the phone first"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
printf '%s\n' '42' 'not json at all' > "$stub/dry.log"
run --
check "42. a log without a usable error still ends with a message, never a raw log line" \
    "$(if [[ "$rc" -eq 1 && "$err" == *"rclone failed without an error message"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

reset_stub
printf '%s\n' \
    '{"level":"info","msg":"Copied (new)","size":3000,"object":"a.jpg"}' \
    '{"level":"error","msg":"Failed to copy: read failed","object":"big.mp4"}' > "$stub/real.log"
echo 1 > "$stub/real.rc"
run -- --apply
check "43. files that failed are named with the reason, the run exits 1 and says to run it again" \
    "$(if [[ "$rc" -eq 1 && "$err" == *"big.mp4"* && "$err" == *"Failed to copy: read failed"* && "$err" == *"Run the same command again"* && "$out" == *"Copied 1 of 2 file(s)"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
printf '%s\n' '{"level":"error","msg":"Failed to copy: write: no space left on device","object":"big.mp4"}' > "$stub/real.log"
run -- --apply
check "44. a full destination is named as such, not as a reason to simply run again" "$(if [[ "$rc" -eq 1 && "$err" == *"is full"* && "$err" == *"Free space"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

echo "phone: interruptions"
reset_stub
echo 30 > "$stub/sleep.txt"
: > "$stub/gone-on-copy.txt"
run -- --apply -j
check "45. a phone that falls asleep mid-transfer stops rclone and exits 4 with the counts" \
    "$(if [[ "$rc" -eq 4 ]] && json_is '.error == "unreachable" and .exit == 4 and .applied == true and .plannedFiles == 2' && ! kill -0 "$(cat "$stub/rclone.pid")" 2>/dev/null; then echo 0; else echo 1; fi)" "rc=$rc $all"
check "45b. the run that lost the phone removed its lock" "$(if [[ ! -e "$tmp/state/pixel.lock" ]]; then echo 0; else echo 1; fi)"

reset_stub
echo 30 > "$stub/sleep.txt"
env PATH="$stub:$PATH" STUB_DIR="$stub" STUB_SECRET_USER="$SECRET_USER" STUB_SECRET_PASS="$SECRET_PASS" \
    RIGZ_PHONE_PROFILES="$profiles" RIGZ_PHONE_STATE_DIR="$tmp/state" RIGZ_PHONE_RCLONE="$stub/rclone" RIGZ_PHONE_PROBE_CMD="$stub/probe-cmd" \
    RIGZ_PHONE_MOUNT_CHECK_CMD="$stub/yes-cmd" OP_ACCOUNT_FULL= OP_ACCOUNT= \
    bash "$SCRIPT" --apply -j > "$tmp/term.out" 2>/dev/null &
script_pid=$!
for _ in $(seq 1 50); do [[ -s "$stub/rclone.pid" ]] && break; sleep 0.1; done
kill -TERM "$script_pid"
rc=0
wait "$script_pid" || rc=$?
out="$(cat "$tmp/term.out")"
sleep 0.3
check "46. SIGTERM stops rclone too, and still prints the JSON object and writes the run log" \
    "$(if [[ "$rc" -eq 143 ]] && json_is '.error == "interrupted" and .exit == 143 and .ok == false' && ! kill -0 "$(cat "$stub/rclone.pid")" 2>/dev/null && [[ "$(tail -1 "$tmp/state/runs.log")" == *'"interrupted"'* ]]; then echo 0; else echo 1; fi)" "rc=$rc $out"
check "46b. the interrupted run removed its lock" "$(if [[ ! -e "$tmp/state/pixel.lock" ]]; then echo 0; else echo 1; fi)"

# A signal while no rclone runs (here: while 1Password is asked) ends the run at once.
reset_stub
env PATH="$stub:$PATH" STUB_DIR="$stub" STUB_SECRET_USER="$SECRET_USER" STUB_SECRET_PASS="$SECRET_PASS" STUB_OP_SLEEP=2 \
    RIGZ_PHONE_PROFILES="$profiles" RIGZ_PHONE_STATE_DIR="$tmp/state" RIGZ_PHONE_RCLONE="$stub/rclone" RIGZ_PHONE_PROBE_CMD="$stub/probe-cmd" \
    RIGZ_PHONE_MOUNT_CHECK_CMD="$stub/yes-cmd" OP_ACCOUNT_FULL= OP_ACCOUNT= \
    bash "$SCRIPT" --apply -j > "$tmp/term.out" 2>/dev/null &
script_pid=$!
for _ in $(seq 1 50); do [[ -s "$stub/op.log" ]] && break; sleep 0.1; done
kill -TERM "$script_pid"
rc=0
wait "$script_pid" || rc=$?
out="$(cat "$tmp/term.out")"
check "46c. a signal before the transfer starts no transfer: exit 143, one JSON object, no rclone copy" \
    "$(if [[ "$rc" -eq 143 && -z "$(transfer_line)" && ! -e "$tmp/state/pixel.lock" ]] && json_is '.error == "interrupted" and .exit == 143'; then echo 0; else echo 1; fi)" "rc=$rc $out / $(argv)"

reset_stub
mkdir -p "$tmp/state/pixel.lock"
echo "$$" > "$tmp/state/pixel.lock/pid"
run -- --apply
check "47. a second run on the same profile is refused while the first one is alive" "$(if [[ "$rc" -eq 1 && "$err" == *"Another rigz tool phone run"* && -z "$(argv)" && -d "$tmp/state/pixel.lock" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
sleep 30 &
live_pid=$!
echo 999999999 > "$tmp/state/pixel.lock/pid"
echo "$live_pid" > "$tmp/state/pixel.lock/child"
run -- --apply
check "47b. a lock whose script is gone still holds while its rclone is alive" "$(if [[ "$rc" -eq 1 && "$err" == *"Another rigz tool phone run"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true
printf '%s\n%s\n' "$$" "Thu Jan  1 00:00:00 1970" > "$tmp/state/pixel.lock/pid"
rm -f "$tmp/state/pixel.lock/child"
run -- --apply
check "47c. a lock of a process id that now belongs to another program is taken over, and the run removes its lock at the end" "$(if [[ "$rc" -eq 0 && "$out" == *"Done"* && ! -e "$tmp/state/pixel.lock" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

echo "phone: what the review found"
reset_stub
printf '%s\n' \
    '{"level":"info","msg":"Copied (new)","size":3000,"object":"a.jpg"}' \
    '{"level":"error","msg":"error reading source root directory: sftp://'"$SECRET_USER"'@192.0.2.10:2222/DCIM/Camera: directory not found","object":"sftp://'"$SECRET_USER"'@192.0.2.10:2222/DCIM/Camera"}' > "$stub/real.log"
echo 1 > "$stub/real.rc"
run -- --apply -j
check "70. the user name that rclone puts into sftp:// addresses reaches no output and no run log" \
    "$(if [[ "$rc" -eq 1 && "$all" != *"$SECRET_USER"* && "$(cat "$tmp/state/runs.log")" != *"$SECRET_USER"* ]] && json_is '.failed == [] and (.errors | length == 1)'; then echo 0; else echo 1; fi)" "rc=$rc $all"

reset_stub
printf '%s\n' \
    '{"level":"error","msg":"Failed to copy: read failed","object":"a.jpg"}' \
    '{"level":"info","msg":"Copied (new)","size":3000,"object":"a.jpg"}' \
    '{"level":"info","msg":"Copied (new)","size":2000,"object":"b.mp4"}' > "$stub/real.log"
run -- --apply -j
check "71. a file that a later attempt copied is not reported as failed" \
    "$(holds json_is '.ok == true and .files == 2 and .failed == [] and .errors == [] and .retried == ["a.jpg"]')" "$out"

geoff="$tmp/geoff pinned"
mkdir -p "$geoff"
write_profile "DCIM/Camera" "$geoff"
reset_stub
printf '%s\n' '{"level":"error","msg":"failed to open directory \"sub\": open '"$geoff"'/sub: permission denied"}' \
    '{"level":"error","msg":"Can'"'"'t retry any of the errors - not attempting retries"}' > "$stub/dry.log"
echo 1 > "$stub/dry.rc"
run -- -j
check "72. words in the destination path do not decide the kind of failure, and the cause is the message" \
    "$(if [[ "$rc" -eq 1 ]] && json_is '.error == "rclone-failed" and (.message | test("permission denied"))'; then echo 0; else echo 1; fi)" "rc=$rc $out"

for root in "/" "$HOME"; do
    write_profile "DCIM/Camera" "$root"
    run --
    check "73. a whole disk or the home folder is refused as a destination ($root)" "$(if [[ "$rc" -eq 2 && "$err" == *"whole disk or the home folder"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
done

write_profile "DCIM/Camera" "$dest"
reset_stub
before="$(wc -l < "$tmp/state/runs.log")"
run -- --bogus
check "74. a usage error adds no line to the run log" "$(if [[ "$(wc -l < "$tmp/state/runs.log")" -eq "$before" ]]; then echo 0; else echo 1; fi)"

echo "transfer log marker" > "$tmp/state/pixel-rclone.log"
printf '%s\n' '= a.jpg' '= b.mp4' '= c.jpg' > "$stub/check.txt"
run -- -c -j
check "75. a check writes its own log and leaves the log of a transfer alone" \
    "$(if [[ "$(cat "$tmp/state/pixel-rclone.log")" == "transfer log marker" ]] && json_is '.ok and (.log | endswith("pixel-check.log"))'; then echo 0; else echo 1; fi)" "$out"

printf 'x' > "$dest/in-flight.jpg.0a1b2c3d.partial"
mkdir -p "$tmp/state/pixel.lock"
printf '%s\n' "$$" > "$tmp/state/pixel.lock/pid"
run -- -c -j
check "76. a check during a transfer does not call its .partial files leftovers" "$(holds json_is '.transferRunning == true and .partials == 1')" "$out / $err"
rm -rf "$tmp/state/pixel.lock" "$dest/in-flight.jpg.0a1b2c3d.partial"

echo "phone: output for scripts and agents"
reset_stub
run -- -j
check "48. --json preview: one object on stdout with the counts and a sample of names" \
    "$(holds json_is '.ok == true and .exit == 0 and .error == null and .applied == false and .files == 2 and .bytes == 5000 and .mode == "copy" and .profile == "pixel" and .sample == ["a.jpg", "b.mp4"] and (.log | endswith("pixel-rclone.log")) and .hostKeyPinned == true')" "$out"
run -- --apply -j
check "49. --json apply: what was copied, what was planned, and no failures" \
    "$(holds json_is '.ok == true and .applied == true and .files == 2 and .bytes == 5000 and .plannedFiles == 2 and .failed == [] and .errors == []')" "$out"
printf '%s\n' '{"level":"info","msg":"Copied (new)","size":3000,"object":"a.jpg"}' '{"level":"error","msg":"Failed to copy: read failed","object":"big.mp4"}' > "$stub/real.log"
echo 1 > "$stub/real.rc"
run -- --apply -j
check "50. --json failed apply: error, exit, the failed files and the reasons" \
    "$(holds json_is '.ok == false and .error == "incomplete" and .exit == 1 and .files == 1 and .failed == ["big.mp4"] and .errors == ["Failed to copy: read failed"] and (.message | length > 0)')" "$out"
run RIGZ_PHONE_PROBE_CMD="$stub/no-cmd" -- -j
check "51. --json failure before the transfer: error and exit code" "$(if [[ "$rc" -eq 4 ]] && json_is '.ok == false and .error == "unreachable" and .exit == 4 and (.hint | length > 0)'; then echo 0; else echo 1; fi)" "rc=$rc $out"
run -- -j --bogus
check "52. --json usage error: an object, not help text" "$(if [[ "$rc" -eq 2 ]] && json_is '.ok == false and .error == "usage" and .exit == 2'; then echo 0; else echo 1; fi)" "rc=$rc $out / $err"
run -- -j -n
check "53. --json option without its value: an object too" "$(if [[ "$rc" -eq 2 ]] && json_is '.error == "usage"'; then echo 0; else echo 1; fi)" "rc=$rc $out"
last_log="$(grep '"profile":"pixel"' "$tmp/state/runs.log" | tail -1)"
check "54. every copy run adds one line to the run log, with a time and no secret" \
    "$(if jq -e '.time and .profile == "pixel"' >/dev/null 2>&1 <<<"$last_log" && [[ "$(cat "$tmp/state/runs.log")" != *"$SECRET_PASS"* ]]; then echo 0; else echo 1; fi)" "$last_log"

echo "phone: check"
reset_stub
printf 'x' > "$dest/c.jpg.1a2b3c4d.partial"
printf 'x' > "$dest/notes.partial"
printf 'x' > "$dest/movie.download.partial"
printf '%s\n' '= a.jpg' '* b.mp4' '+ c.jpg' > "$stub/check.txt"
run -- -c
check "55. --check names files with another size, counts missing ones, and exits 1" \
    "$(if [[ "$rc" -eq 1 && "$out" == *"1 file(s) here have another size"* && "$out" == *"b.mp4"* && "$out" == *"1 file(s) on the phone are missing here"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
check "56. --check reports rclone's leftovers only, and keeps them without --apply" \
    "$(if [[ "$out" == *"1 leftover .partial"* && -e "$dest/c.jpg.1a2b3c4d.partial" ]]; then echo 0; else echo 1; fi)" "$out"
check "57. --check compares by size, one way, phone to here, with the same exclusions" \
    "$(holds grep -q '^check :sftp:DCIM/Camera .*--size-only --one-way --combined - --exclude .trashed-\*' "$stub/argv.log")" "$(argv)"
run -- -c -j
check "58. --json check with a size mismatch: error size-differs, the names, exit 1" \
    "$(if [[ "$rc" -eq 1 ]] && json_is '.ok == false and .error == "size-differs" and .exit == 1 and .phoneFiles == 3 and .missingHere == 1 and .sizeDiffers == 1 and .differing == ["b.mp4"] and .partials == 1'; then echo 0; else echo 1; fi)" "rc=$rc $out"
printf '%s\n' '= a.jpg' '= b.mp4' '= c.jpg' > "$stub/check.txt"
run -- -c --apply
check "59. --check --apply removes rclone's leftovers, keeps other files, and exits 0 when all is here" \
    "$(if [[ "$rc" -eq 0 && "$out" == *"Removed 1 leftover"* && "$out" == *"Every file of DCIM/Camera is here"* && ! -e "$dest/c.jpg.1a2b3c4d.partial" && -e "$dest/notes.partial" && -e "$dest/movie.download.partial" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
rm -f "$dest/notes.partial" "$dest/movie.download.partial"

printf '%s\n' '= a.jpg' '! b.mp4' > "$stub/check.txt"
run -- -c -j
check "60. a comparison that did not cover every file is a failure, never a clean result" \
    "$(if [[ "$rc" -eq 1 ]] && json_is '.ok == false and .error == "check-incomplete" and .compared == 1 and .phoneFiles == 3'; then echo 0; else echo 1; fi)" "rc=$rc $out"
printf '%s\n' '= a.jpg' > "$stub/check.txt"
printf '#!/usr/bin/env bash\nn="$(cat "$STUB_DIR/probes.txt" 2>/dev/null || echo 0)"; echo $((n + 1)) > "$STUB_DIR/probes.txt"; [[ "$n" -lt 1 ]]\n' > "$stub/once-cmd"
chmod +x "$stub/once-cmd"
run RIGZ_PHONE_PROBE_CMD="$stub/once-cmd" -- -c
check "61. a phone that falls asleep during the comparison exits 4" "$(if [[ "$rc" -eq 4 && "$err" == *"stopped answering during the comparison"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

echo "phone: profiles"
rm -f "$profiles"
reset_stub
run RIGZ_PHONE_PROBE_CMD="$stub/no-cmd" -- --add pixel --host 192.0.2.10 --remote /DCIM/Camera/ --dest "$tmp/new dest/" \
    --op-user 'op://Vault/Item/username' --op-pass 'op://Vault/Item/password' --op-account example.1password.com
check "62. --add writes the profile from its options, without a prompt" \
    "$(if [[ "$rc" -eq 0 ]] && jq -e --arg d "$tmp/new dest" '.pixel.host == "192.0.2.10" and .pixel.port == 2222 and .pixel.remote == "DCIM/Camera" and .pixel.dest == $d and .pixel.transfers == 2 and .pixel.opAccount == "example.1password.com" and (.pixel | has("hostKeys") | not)' "$profiles" >/dev/null 2>&1; then echo 0; else echo 1; fi)" "rc=$rc $all $(cat "$profiles" 2>/dev/null)"
check "63. the profile file is readable by its owner only and holds no password" \
    "$(if [[ "$(stat -c '%a' "$profiles" 2>/dev/null || stat -f '%Lp' "$profiles")" == "600" && "$(cat "$profiles")" != *"$SECRET_PASS"* ]]; then echo 0; else echo 1; fi)" "$(ls -l "$profiles")"
run -- --add pixel --host 192.0.2.99 --remote DCIM --dest "$dest" --op-user 'op://V/I/username' --op-pass 'op://V/I/password'
check "64. --add refuses to replace a profile without --force" "$(if [[ "$rc" -eq 2 && "$err" == *"already exists"* ]] && jq -e '.pixel.host == "192.0.2.10"' "$profiles" >/dev/null; then echo 0; else echo 1; fi)" "rc=$rc $all"
run -- --add other --host 192.0.2.11 --remote DCIM --dest "$dest" --op-user 'op://V/I/username'
check "65. --add without a terminal and with a value missing fails, naming the field" "$(if [[ "$rc" -eq 2 && "$err" == *"opUser and opPass"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"

run RIGZ_PHONE_PROBE_CMD="$stub/no-cmd" -- --add zero --host 192.0.2.12 --port 08222 --remote DCIM --dest "$tmp/zero dest" \
    --op-user 'op://V/I/username' --op-pass 'op://V/I/password'
check "65b. a port with a leading zero is stored as the decimal number" \
    "$(if [[ "$rc" -eq 0 && "$err" != *"value too great"* && "$(jq -r '.zero.port' "$profiles")" == "8222" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all"
jq 'del(.zero)' "$profiles" > "$profiles.tmp" && mv "$profiles.tmp" "$profiles"

run -- --pin
check "66. --pin stores only key lines of the scan, not its banner lines" \
    "$(if [[ "$rc" -eq 0 && "$(jq -r '.pixel.hostKeys' "$profiles")" == "ecdsa-sha2-nistp256 AAAAkeydata" ]]; then echo 0; else echo 1; fi)" "rc=$rc $all $(jq -c '.pixel.hostKeys' "$profiles")"
jq '.pixel.exclude = ["*.tmp"]' "$profiles" > "$profiles.tmp" && mv "$profiles.tmp" "$profiles"
run RIGZ_PHONE_PROBE_CMD="$stub/no-cmd" -- --add pixel --force --host 192.0.2.10 --remote DCIM/Camera --dest "$dest" \
    --op-user 'op://Vault/Item/username' --op-pass 'op://Vault/Item/password' -j
check "67. --add --force keeps the exclude list and the pinned key of the same phone" \
    "$(if [[ "$rc" -eq 0 ]] && json_is '.ok and .hostKeyPinned == true' && jq -e '.pixel.exclude == ["*.tmp"] and .pixel.hostKeys == "ecdsa-sha2-nistp256 AAAAkeydata" and (.pixel | has("opAccount") | not)' "$profiles" >/dev/null; then echo 0; else echo 1; fi)" "rc=$rc $out $(cat "$profiles")"
run -- -l -j
check "68. --list --json lists the profiles, the normalised destination, reachability and pinning" \
    "$(if [[ "$(grep -c . <<<"$out")" -eq 1 ]] && jq -e --arg d "$dest" '.ok and (.profiles | length == 1) and .profiles[0].name == "pixel" and .profiles[0].reachable == true and .profiles[0].hostKeyPinned == true and .profiles[0].dest == $d' >/dev/null 2>&1 <<<"$out"; then echo 0; else echo 1; fi)" "$out"
jq '.pixel.port = "abc" | .pixel.host = ""' "$profiles" > "$profiles.tmp" && mv "$profiles.tmp" "$profiles"
run -- -l -j
check "69. --list --json survives a profile with a broken port and an empty host" "$(holds json_is '.ok and .profiles[0].reachable == false')" "rc=$rc $out / $err"

echo
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
