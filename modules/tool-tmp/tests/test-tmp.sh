#!/usr/bin/env bash
# Unit tests for rigz tool tmp. Hermetic: canned filesystem facts, no real /tmp access beyond a fake dir.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_linux; then
    printf "  ⏭ rigz tool tmp tests (skipped, needs Linux)\n"
    exit 0
fi
passed=0
failed=0
ok()  { printf "  ✔ %s\n" "$1"; passed=$((passed + 1)); }
bad() { printf "  ✘ %s\n%s\n" "$1" "$2"; failed=$((failed + 1)); }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
GIB=$((1024 * 1024 * 1024))

# Canned facts: "<dir> <type> <size> <used> <avail> <pct>" lines in $FACTS_FILE; unlisted dirs fail.
cat > "$tmp/facts.sh" <<'EOF'
#!/usr/bin/env bash
awk -v d="$1" '$1 == d { print $2, $3, $4, $5, $6; found = 1 } END { exit !found }' "$FACTS_FILE"
EOF
chmod +x "$tmp/facts.sh"
mkdir -p "$tmp/fake-tmp" "$tmp/fake-win" "$tmp/other"

# run <facts> [extra env...] -> sets out, rc
run() {
    local facts="$1"; shift
    printf '%s\n' "$facts" > "$tmp/facts.txt"
    rc=0
    out="$(env FACTS_FILE="$tmp/facts.txt" RIGZ_TMP_FACTS_CMD="$tmp/facts.sh" TMP_ROOT_DIR="$tmp/fake-tmp" \
        TMP_WIN_DRIVE="$tmp/fake-win" FSTAB_PATH="$tmp/fstab" TMPDIR= "$@" \
        bash "$ROOT/modules/tool-tmp/tmp.sh" 2>&1)" || rc=$?
}
T="$tmp/fake-tmp"; W="$tmp/fake-win"
: > "$tmp/fstab"
root="/ ext4 $((1007 * GIB)) $((31 * GIB)) $((926 * GIB)) 4"
win="$W 9p $((930 * GIB)) $((129 * GIB)) $((801 * GIB)) 14"

# 1. tmpfs 7.8G full: fails, names /tmp and the tmpfs cause, not the disk
run "$T tmpfs $((8 * GIB)) $((8 * GIB)) 0 100
$root
$win"
if (( rc == 1 )) && [[ "$out" == *"❌  $T"*"FULL"* && "$out" == *"is a full tmpfs"*"/ has 926"*"not the disk"* ]]; then
    ok "1. full tmpfs fails and names the tmpfs, not the disk"
else bad "1. full tmpfs" "rc=$rc $out"; fi

# 2. small, nearly empty tmpfs: only the headroom warning
run "$T tmpfs $((8 * GIB)) $((GIB / 4)) $((8 * GIB)) 3
$root
$win"
if (( rc == 0 )) && [[ "$out" == *"tmpfs is only 8.0G"* && "$out" != *"❌"* && "$out" != *"nearly full"* ]]; then
    ok "2. small idle tmpfs warns about headroom only"
else bad "2. small tmpfs" "rc=$rc $out"; fi

# 3. large, nearly empty tmpfs: no warning
run "$T tmpfs $((32 * GIB)) $((GIB / 4)) $((32 * GIB)) 1
$root
$win"
if (( rc == 0 )) && [[ "$out" != *"❌"* && "$out" != *"⚠️"* ]]; then
    ok "3. large idle tmpfs passes clean"
else bad "3. large tmpfs" "rc=$rc $out"; fi

# 4. /tmp on the root filesystem with ample space: passes
run "$T ext4 $((1007 * GIB)) $((31 * GIB)) $((926 * GIB)) 4
$root
$win"
if (( rc == 0 )) && [[ "$out" != *"❌"* && "$out" != *"⚠️"* ]]; then
    ok "4. /tmp on ample root fs passes"
else bad "4. root fs" "rc=$rc $out"; fi

# 5. 80-94% warns without failing
run "$T tmpfs $((32 * GIB)) $((27 * GIB)) $((5 * GIB)) 85
$root
$win"
if (( rc == 0 )) && [[ "$out" == *"⚠️  $T"*"nearly full"* ]]; then
    ok "5. 85% warns without failing"
else bad "5. warn" "rc=$rc $out"; fi

# 6. \$TMPDIR on a different filesystem is checked too
run "$T tmpfs $((32 * GIB)) 0 $((32 * GIB)) 0
$tmp/other ext4 $((10 * GIB)) $((10 * GIB)) 0 100
$root
$win" TMPDIR="$tmp/other"
if (( rc == 1 )) && [[ "$out" == *"❌  $tmp/other"*"FULL"* ]]; then
    ok "6. \$TMPDIR on another filesystem is checked"
else bad "6. TMPDIR" "rc=$rc $out"; fi

# 7. full root filesystem and full Windows drive are told apart
run "$T ext4 $((1007 * GIB)) $((1007 * GIB)) 0 100
/ ext4 $((1007 * GIB)) $((1007 * GIB)) 0 100
$W 9p $((930 * GIB)) $((930 * GIB)) 0 100"
if (( rc == 1 )) && [[ "$out" == *"/ is full"*"resize"* && "$out" == *"Windows host drive"*"is full"* ]]; then
    ok "7. full root and full Windows drive are distinguished"
else bad "7. causes" "rc=$rc $out"; fi

# 8. missing /mnt/c: skipped, not a failure
run "$T tmpfs $((32 * GIB)) 0 $((32 * GIB)) 0
$root" TMP_WIN_DRIVE="$tmp/absent"
if (( rc == 0 )) && [[ "$out" == *"absent"*"skipped (not mounted"* ]]; then
    ok "8. absent Windows drive is skipped quietly"
else bad "8. no /mnt/c" "rc=$rc $out"; fi

# 9. unreadable facts: skipped, not a failure
run ""
if (( rc == 0 )) && [[ "$out" == *"skipped (cannot read filesystem facts)"* && "$out" != *"❌"* ]]; then
    ok "9. unreadable facts are skipped quietly"
else bad "9. unreadable" "rc=$rc $out"; fi

# 10. -a is read-only, picks stale regenerable dirs only, and prints fixes by mount source
mkdir -p "$T/pytest-of-me/x" "$T/pytest-of-fresh/x"
head -c 2000000 /dev/zero > "$T/pytest-of-me/x/f"
head -c 2000000 /dev/zero > "$T/pytest-of-fresh/x/f"
touch -d '3 days ago' "$T/pytest-of-me"
printf '%s\n' "tmpfs /tmp tmpfs defaults 0 0" > "$tmp/fstab"
printf '%s\n' "$T tmpfs $((8 * GIB)) $((8 * GIB)) 0 100" "$root" "$win" > "$tmp/facts.txt"
rc=0
out="$(env FACTS_FILE="$tmp/facts.txt" RIGZ_TMP_FACTS_CMD="$tmp/facts.sh" TMP_ROOT_DIR="$T" TMP_WIN_DRIVE="$W" \
    FSTAB_PATH="$tmp/fstab" TMPDIR= TMP_BIG_MIB=1 bash "$ROOT/modules/tool-tmp/tmp.sh" -a 2>&1)" || rc=$?
if (( rc == 1 )) && [[ "$out" == *"[pytest temp dirs: usually safe to delete]"* \
    && "$out" == *"rm -rf -- $T/pytest-of-me"* && "$out" != *"rm -rf -- $T/pytest-of-fresh"* \
    && "$out" == *"mount source: fstab"* && "$out" != *"systemctl mask"* && -d "$T/pytest-of-me" ]]; then
    ok "10. -a annotates, offers only stale rm lines, matches fstab advice, deletes nothing"
else bad "10. analyse" "rc=$rc $out"; fi

# 11. no code path runs sudo, rm, or systemctl
if ! grep -nE '^[^#]*(^|[;&|(]|\$\()[[:space:]]*(sudo|rm|systemctl)[[:space:]]' "$ROOT/modules/tool-tmp/tmp.sh" | grep -v 'echo\|printf' >/dev/null; then
    ok "11. script never executes sudo, rm, or systemctl"
else bad "11. forbidden commands" "$(grep -nE '(sudo|rm|systemctl) ' "$ROOT/modules/tool-tmp/tmp.sh")"; fi

# 12. the check hook: a full drive of the Windows host waits for a person, and is no fault. No hook
# of the module can free the space, so a fault here would be one that rigz setup cannot repair.
hook() { # hook <facts> -> sets out, rc
    printf '%s\n' "$1" > "$tmp/facts.txt"
    rc=0
    out="$(env FACTS_FILE="$tmp/facts.txt" RIGZ_TMP_FACTS_CMD="$tmp/facts.sh" TMP_ROOT_DIR="$tmp/fake-tmp" \
        TMP_WIN_DRIVE="$tmp/fake-win" FSTAB_PATH="$tmp/fstab" TMPDIR= \
        bash "$ROOT/tests/shell/run-hook.sh" check tool-tmp 2>&1)" || rc=$?
}
hook "$T ext4 $((1007 * GIB)) $((31 * GIB)) $((926 * GIB)) 4
$root
$W 9p $((150 * GIB)) $((142 * GIB)) $((8 * GIB)) 95"
full="$out"
hook "$T ext4 $((1007 * GIB)) $((31 * GIB)) $((926 * GIB)) 4
$root
$win"
if [[ "$full" == *"host drive FULL"*"needs-person: a temporary folder or its drive is full"*"(fix: rigz tool tmp -a)"* \
    && "$full" != *"failed:"* && "$rc" -eq 0 && "$out" == *"ok: the temporary folders are in order"* ]]; then
    ok "12. the check hook: a full host drive waits for a person, and folders in order are ok"
else bad "12. the check hook" "rc=$rc full: $full | ok: $out"; fi

printf "\n%d passed, %d failed\n" "$passed" "$failed"
(( failed == 0 ))
