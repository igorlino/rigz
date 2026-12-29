#!/usr/bin/env bash
# Tests for the macOS side of rigz tool phone (modules/tool-phone/lib/phone-platform.sh): disks under
# /Volumes that are not connected, and the re-run under bash 5 when the stock bash 3.2 starts
# the script. The parts that are the same on every operating system are tested in
# modules/tool-phone/tests/test-phone.sh. Hermetic: no phone, no 1Password, no real rclone, every path in a
# temp dir.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_macos; then
    printf "  ⏭ phone platform tests, macOS part (skipped, needs macOS)\n"
    exit 0
fi
SCRIPT="$ROOT/modules/tool-phone/phone.sh"
PLATFORM="$ROOT/modules/tool-phone/lib/phone-platform.sh"
passed=0
failed=0
ok()  { printf "  ✔ %s\n" "$1"; passed=$((passed + 1)); }
bad() { printf "  ✘ %s\n%s\n" "$1" "${2:-}"; failed=$((failed + 1)); }
check() { # check <description> <0 when it holds> [detail]
    if [[ "$2" -eq 0 ]]; then ok "$1"; else bad "$1" "${3:-}"; fi
}

tmp="$(cd -- "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
stub="$tmp/stub"
vol="$tmp/Volumes"
mkdir -p "$stub" "$vol/My Disk" "$tmp/state"
ln -s / "$vol/System Disk"

echo "phone platform: the functions phone.sh relies on"
export RIGZ_PHONE_MNT_ROOT="$vol"
# shellcheck source=modules/tool-phone/lib/phone-platform.sh
source "$PLATFORM"
missing=""
for fn in phone_platform_init phone_normalize_dest phone_dest_volume phone_volume_mounted phone_mount_hint phone_dest_example; do
    declare -F "$fn" >/dev/null || missing="$missing $fn"
done
check "1. every function of the contract is defined" "$(if [[ -z "$missing" ]]; then echo 0; else echo 1; fi)" "missing:$missing"
check "2. a path only loses its trailing slash" \
    "$(if [[ "$(phone_normalize_dest '/Users/u/My Photos/')" == "/Users/u/My Photos" && "$(phone_normalize_dest '/')" == "/" ]]; then echo 0; else echo 1; fi)" "$(phone_normalize_dest '/Users/u/My Photos/')"
check "3. only a path under /Volumes has a volume that must be mounted, and its name can hold spaces" \
    "$(if [[ "$(phone_dest_volume "$vol/My Disk/Photos/Pixel")" == "$vol/My Disk" && "$(phone_dest_volume "$vol/My Disk")" == "$vol/My Disk" \
        && -z "$(phone_dest_volume /Users/u/Photos)" && -z "$(phone_dest_volume "$vol")" && -z "$(phone_dest_volume "$vol/")" ]]; then echo 0; else echo 1; fi)" \
    "$(phone_dest_volume "$vol/My Disk/Photos/Pixel")"
check "4. a plain directory and a missing one are not mounted volumes; / and a link to the system disk are" \
    "$(if ! phone_volume_mounted "$vol/My Disk" && ! phone_volume_mounted "$vol/Gone" && phone_volume_mounted / && phone_volume_mounted "$vol/System Disk"; then echo 0; else echo 1; fi)"
check "5. the mount hint names the disk" \
    "$(if [[ "$(phone_mount_hint "$vol/My Disk")" == *'Connect the disk "My Disk"'* ]]; then echo 0; else echo 1; fi)" "$(phone_mount_hint "$vol/My Disk")"

echo "phone platform: bash 5"
# The first file phone.sh sources is the platform file, and the first command of the platform
# file sources the guard: under bash 3.2 nothing that needs bash 4 may be read before the re-run.
first_script="$(awk '$1 == "source" { print; exit }' "$SCRIPT")"
first_platform="$(awk '$0 !~ /^[[:space:]]*(#|$)/ { print; exit }' "$PLATFORM")"
check "6. phone.sh sources the platform file first, and that file sources require-bash.sh first" \
    "$(if [[ "$first_script" == 'source "$RIGZ_ROOT/modules/tool-phone/lib/phone-platform.sh"' && "$first_platform" == 'source '*'/require-bash.sh"' ]]; then echo 0; else echo 1; fi)" "$first_script | $first_platform"
# An old bash exists on stock macOS only; on another system (a sibling's machine that checks a
# port) the case says that it did not run. On macOS a missing old bash is a failure.
old_bash="${RIGZ_TEST_OLD_BASH:-/bin/bash}"
if "$old_bash" -c '[ "${BASH_VERSINFO[0]}" -lt 5 ]' 2>/dev/null; then
    new_bash="$BASH"
    "$new_bash" -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]' 2>/dev/null || new_bash=/opt/homebrew/bin/bash
    rc=0
    out="$(RIGZ_BASH_CANDIDATES="$new_bash" "$old_bash" "$SCRIPT" --bogus 'two words' 2>&1)" || rc=$?
    check "7. started by an old bash, phone.sh re-runs under bash 5 and keeps its arguments" \
        "$(if [[ "$rc" -eq 2 && "$out" == *"Unknown argument: --bogus"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $out"
    rc=0
    out="$(RIGZ_BASH_CANDIDATES="$tmp/no-bash" "$old_bash" "$SCRIPT" -h 2>&1)" || rc=$?
    check "8. without a bash 5 it stops with the fix, not with a syntax error" \
        "$(if [[ "$rc" -eq 1 && "$out" == *"needs bash 5 or newer"* && "$out" != *"syntax error"* ]]; then echo 0; else echo 1; fi)" "rc=$rc $out"
elif ! platform_is_macos; then
    printf "  ⏭ 7-8. re-run under bash 5 (skipped, needs macOS: no bash 3.2/4.x here; set RIGZ_TEST_OLD_BASH to run them)\n"
else
    bad "7. an old bash for the re-run tests" "$old_bash is missing or is bash 5+; set RIGZ_TEST_OLD_BASH to a bash 3.2/4.x"
fi

echo "phone platform: through rigz tool phone"
cat > "$stub/rclone" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/argv.log"
case "$1" in
    version) echo "rclone v1.76.1" ;;
    obscure) cat >/dev/null; echo "OBSCURED-TOKEN" ;;
esac
exit 0
STUB
cat > "$stub/op" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    read) printf 'value' ;;
esac
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/yes-cmd"
chmod +x "$stub/rclone" "$stub/op" "$stub/yes-cmd"
profiles="$tmp/phones.json"
jq -n --arg dest "$vol/My Disk/Photos/Pixel/" '{pixel: {host: "192.0.2.10", port: 2222, remote: "DCIM/Camera", dest: $dest,
    opUser: "op://Vault/Item/username", opPass: "op://Vault/Item/password", opAccount: "example.1password.com"}}' > "$profiles"

# run [VAR=value ...] -- <phone.sh args>  -> sets out, err, rc
run() {
    local envs=()
    while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
    shift
    : > "$stub/argv.log"
    rc=0
    out="$(env PATH="$stub:$PATH" STUB_DIR="$stub" RIGZ_PHONE_PROFILES="$profiles" RIGZ_PHONE_STATE_DIR="$tmp/state" \
        RIGZ_PHONE_RCLONE="$stub/rclone" RIGZ_PHONE_PROBE_CMD="$stub/yes-cmd" OP_ACCOUNT_FULL= OP_ACCOUNT= \
        ${envs[@]+"${envs[@]}"} bash "$SCRIPT" "$@" 2>"$tmp/stderr.txt")" || rc=$?
    err="$(cat "$tmp/stderr.txt")"
}

# The real mount check runs here: "My Disk" is a plain directory, as a folder is that was made
# under /Volumes while the disk was away.
run --
check "9. a destination on a disk that is not connected is refused, with the hint, before rclone runs" \
    "$(if [[ "$rc" -eq 1 && "$err" == *"$vol/My Disk is not a mounted volume"* && "$err" == *'Connect the disk "My Disk"'* && ! -s "$stub/argv.log" ]]; then echo 0; else echo 1; fi)" "rc=$rc $err"
run RIGZ_PHONE_MOUNT_CHECK_CMD="$stub/yes-cmd" --
check "10. on a connected disk the destination of the profile is what rclone copies to" \
    "$(if [[ "$rc" -eq 0 && "$(grep '^copy ' "$stub/argv.log")" == "copy :sftp:DCIM/Camera $vol/My Disk/Photos/Pixel "* ]]; then echo 0; else echo 1; fi)" "rc=$rc $(cat "$stub/argv.log") $err"
run -- -h
check "11. the help gives destination examples of this system" "$(if [[ "$rc" -eq 0 && "$out" == *'/Volumes/Photos'* ]]; then echo 0; else echo 1; fi)" "$out"

echo
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
