#!/usr/bin/env bash
# Tests for the WSL2 / Linux side of rigz tool phone (modules/tool-phone/lib/phone-platform.sh): Windows
# drive letters and drives that are not mounted. The parts that are the same on every
# operating system are tested in modules/tool-phone/tests/test-phone.sh. Hermetic: no phone, no 1Password,
# no real rclone, every path in a temp dir.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_linux; then
    printf "  ⏭ phone platform tests, Linux part (skipped, needs Linux)\n"
    exit 0
fi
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
mkdir -p "$stub" "$tmp/mnt/d" "$tmp/state"

echo "phone platform: the functions phone.sh relies on"
export RIGZ_PHONE_MNT_ROOT="$tmp/mnt"
# shellcheck source=modules/tool-phone/lib/phone-platform.sh
source "$ROOT/modules/tool-phone/lib/phone-platform.sh"
missing=""
for fn in phone_platform_init phone_normalize_dest phone_dest_volume phone_volume_mounted phone_mount_hint phone_dest_example; do
    declare -F "$fn" >/dev/null || missing="$missing $fn"
done
check "1. every function of the contract is defined" "$(if [[ -z "$missing" ]]; then echo 0; else echo 1; fi)" "missing:$missing"
win_path="D:\\Photos\\Pixel 10\\"
check "2. a Windows path becomes a path on the mounted drive" \
    "$(if [[ "$(phone_normalize_dest "$win_path")" == "$tmp/mnt/d/Photos/Pixel 10" && "$(phone_normalize_dest 'e:/x')" == "$tmp/mnt/e/x" && "$(phone_normalize_dest 'D:')" == "$tmp/mnt/d" ]]; then echo 0; else echo 1; fi)" "$(phone_normalize_dest "$win_path")"
check "3. a Linux path only loses its trailing slash" \
    "$(if [[ "$(phone_normalize_dest '/home/u/Photos/')" == "/home/u/Photos" && "$(phone_normalize_dest '/')" == "/" ]]; then echo 0; else echo 1; fi)" "$(phone_normalize_dest '/home/u/Photos/')"
check "4. only a path on a Windows drive has a volume that must be mounted" \
    "$(if [[ "$(phone_dest_volume "$tmp/mnt/d/Photos")" == "$tmp/mnt/d" && "$(phone_dest_volume "$tmp/mnt/d")" == "$tmp/mnt/d" && -z "$(phone_dest_volume /home/u/Photos)" && -z "$(phone_dest_volume "$tmp/mnt/wsl/x")" ]]; then echo 0; else echo 1; fi)" "$(phone_dest_volume "$tmp/mnt/d/Photos")"
check "5. a plain directory is not a mounted volume, / is" "$(if ! phone_volume_mounted "$tmp/mnt/d" && phone_volume_mounted /; then echo 0; else echo 1; fi)"
check "6. the mount hint names the drive letter and the mount command" \
    "$(if [[ "$(phone_mount_hint "$tmp/mnt/d")" == *"mount -t drvfs D: $tmp/mnt/d"* ]]; then echo 0; else echo 1; fi)" "$(phone_mount_hint "$tmp/mnt/d")"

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
jq -n '{pixel: {host: "192.0.2.10", port: 2222, remote: "DCIM/Camera", dest: "D:\\Photos\\Pixel",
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
        "${envs[@]}" bash "$SCRIPT" "$@" 2>"$tmp/stderr.txt")" || rc=$?
    err="$(cat "$tmp/stderr.txt")"
}

# The real mount check runs here: $tmp/mnt/d is a plain directory, as an unplugged drive is.
run --
check "7. a destination on a drive that is not mounted is refused, with the mount command, before rclone runs" \
    "$(if [[ "$rc" -eq 1 && "$err" == *"$tmp/mnt/d is not a mounted volume"* && "$err" == *"mount -t drvfs D:"* && ! -s "$stub/argv.log" ]]; then echo 0; else echo 1; fi)" "rc=$rc $err"
run RIGZ_PHONE_MOUNT_CHECK_CMD="$stub/yes-cmd" --
check "8. on a mounted drive the Windows path of the profile is what rclone copies to" \
    "$(if [[ "$rc" -eq 0 && "$(grep '^copy ' "$stub/argv.log")" == "copy :sftp:DCIM/Camera $tmp/mnt/d/Photos/Pixel "* ]]; then echo 0; else echo 1; fi)" "rc=$rc $(cat "$stub/argv.log") $err"
run -- -h
check "9. the help gives destination examples of this system" "$(if [[ "$rc" -eq 0 && "$out" == *'D:\Photos'* ]]; then echo 0; else echo 1; fi)" "$out"

echo
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
