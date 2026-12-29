#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-tmp/tmp.sh
# Checks and analyses temp-dir capacity (/tmp and $TMPDIR). A RAM-backed /tmp
# (tmpfs) fills long before the WSL virtual disk does, and "disk full" errors do
# not say which filesystem is full. Read-only: it never deletes files, never runs
# sudo or systemctl, and never edits /etc. Fixes are printed for the operator.

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"

# Thresholds in one place; override through the environment.
TMP_MIN_TMPFS_GIB="${TMP_MIN_TMPFS_GIB:-16}"
TMP_WARN_PCT="${TMP_WARN_PCT:-80}"
TMP_FAIL_PCT="${TMP_FAIL_PCT:-95}"
TMP_TOP_N="${TMP_TOP_N:-10}"
TMP_DU_TIMEOUT="${TMP_DU_TIMEOUT:-20}"
TMP_BIG_MIB="${TMP_BIG_MIB:-50}"
# Only entries untouched this long are offered for deletion; a live session's scratch is never one.
TMP_STALE_DAYS="${TMP_STALE_DAYS:-1}"
# Test seams: canned facts command, mount points, and fstab path.
RIGZ_TMP_FACTS_CMD="${RIGZ_TMP_FACTS_CMD:-}"
TMP_ROOT_DIR="${TMP_ROOT_DIR:-/tmp}"
TMP_WIN_DRIVE="${TMP_WIN_DRIVE:-/mnt/c}"
FSTAB_PATH="${FSTAB_PATH:-/etc/fstab}"

show_usage() {
    cat <<'EOF'
Usage: rigz tool tmp [OPTIONS]

Options:
  -c, --check     Check /tmp and $TMPDIR capacity and show which volume (/tmp, /, Windows drive) is under pressure (default)
  -a, --analyse   Also name the cause, list the largest entries with owner and age, annotate regenerable ones, and print fixes
  -h, --help      Show this help message

Read-only: nothing is deleted, no sudo is run, and no file under /etc is edited. Fixes are printed for you to run.
Thresholds (environment): TMP_MIN_TMPFS_GIB=16, TMP_WARN_PCT=80, TMP_FAIL_PCT=95.
EOF
}

# facts <dir> -> "<fstype> <size> <used> <avail> <use%>" (bytes), or nonzero when unreadable.
facts() {
    local dir="$1" out
    if [[ -n "$RIGZ_TMP_FACTS_CMD" ]]; then
        $RIGZ_TMP_FACTS_CMD "$dir"
        return
    fi
    command -v df >/dev/null 2>&1 || return 1
    out="$(df -P -T -B1 -- "$dir" 2>/dev/null | awk 'NR==2 { sub(/%/, "", $6); print $2, $3, $4, $5, $6 }')" || return 1
    [[ -n "$out" ]] || return 1
    printf '%s\n' "$out"
}

human() {
    awk -v b="$1" 'BEGIN {
        split("B K M G T", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i]
    }'
}

GIB=$((1024 * 1024 * 1024))

# Fields of the last facts() call.
F_TYPE="" F_SIZE=0 F_USED=0 F_AVAIL=0 F_PCT=0
load_facts() {
    local line
    line="$(facts "$1")" || return 1
    read -r F_TYPE F_SIZE F_USED F_AVAIL F_PCT <<<"$line"
    [[ "$F_SIZE" =~ ^[0-9]+$ && "$F_PCT" =~ ^[0-9]+$ ]] || return 1
}

volume_line() {
    local label="$1" dir="$2"
    if ! load_facts "$dir"; then
        printf "  ℹ️   %-12s skipped (cannot read filesystem facts)\n" "$label"
        return 0
    fi
    printf "  • %-12s %-7s size %-7s used %-7s free %-7s %s%%\n" \
        "$label" "$F_TYPE" "$(human "$F_SIZE")" "$(human "$F_USED")" "$(human "$F_AVAIL")" "$F_PCT"
}

# Directories to inspect: /tmp plus $TMPDIR when it differs.
temp_dirs() {
    printf '%s\n' "$TMP_ROOT_DIR"
    if [[ -n "${TMPDIR:-}" && "${TMPDIR%/}" != "$TMP_ROOT_DIR" && -d "$TMPDIR" ]]; then
        printf '%s\n' "${TMPDIR%/}"
    fi
}

# Causes found by the last check_dir/check_volumes calls, consumed by analyse.
CAUSES=()

check_dir() {
    local dir="$1" status=0
    if ! load_facts "$dir"; then
        printf "  ℹ️   %-12s skipped (cannot read filesystem facts)\n" "$dir"
        return 0
    fi
    local summary
    summary="$F_TYPE $(human "$F_SIZE"), $F_PCT% used, $(human "$F_AVAIL") free"
    if (( F_PCT >= TMP_FAIL_PCT )); then
        printf "  ❌  %-12s FULL: %s\n" "$dir" "$summary"
        if [[ "$F_TYPE" == "tmpfs" ]]; then
            CAUSES+=("tmpfs:$dir")
        else
            CAUSES+=("rootfs:$dir")
        fi
        status=1
    elif (( F_PCT >= TMP_WARN_PCT )); then
        printf "  ⚠️  %-12s nearly full: %s\n" "$dir" "$summary"
        [[ "$F_TYPE" == "tmpfs" ]] && CAUSES+=("tmpfs:$dir")
    else
        printf "  ✅  %-12s %s\n" "$dir" "$summary"
    fi
    if [[ "$F_TYPE" == "tmpfs" ]] && (( F_SIZE < TMP_MIN_TMPFS_GIB * GIB )); then
        printf "  ⚠️  %-12s tmpfs is only %s (RAM-backed); heavy runs can exhaust it (want >= %sG, or move it to disk: rigz tool tmp -a)\n" \
            "$dir" "$(human "$F_SIZE")" "$TMP_MIN_TMPFS_GIB"
    fi
    return "$status"
}

check_volumes() {
    local dir
    echo "==> Checking temp-dir capacity..."
    local rc=0
    while IFS= read -r dir; do
        check_dir "$dir" || rc=1
    done < <(temp_dirs)

    echo "  Volumes:"
    while IFS= read -r dir; do
        volume_line "$dir" "$dir"
    done < <(temp_dirs)
    volume_line "/" "/"
    if load_facts "/" && (( F_PCT >= TMP_FAIL_PCT )); then
        CAUSES+=("rootfs:/")
        printf "  ❌  %-12s FULL: %s used of %s\n" "/" "$F_PCT%" "$(human "$F_SIZE")"
        rc=1
    fi
    if [[ -d "$TMP_WIN_DRIVE" ]]; then
        volume_line "$TMP_WIN_DRIVE" "$TMP_WIN_DRIVE"
        if load_facts "$TMP_WIN_DRIVE" && (( F_PCT >= TMP_FAIL_PCT )); then
            CAUSES+=("windrive:$TMP_WIN_DRIVE")
            printf "  ❌  %-12s host drive FULL: the WSL virtual disk cannot grow\n" "$TMP_WIN_DRIVE"
            rc=1
        fi
    else
        printf "  ℹ️   %-12s skipped (not mounted; non-WSL host or drive automount off)\n" "$TMP_WIN_DRIVE"
    fi
    return "$rc"
}

# One line naming the cause, so "disk full" is never ambiguous.
print_causes() {
    local c root_free=""
    if load_facts "/"; then
        root_free="/ has $(human "$F_AVAIL") free"
    fi
    echo
    echo "==> Cause"
    if (( ${#CAUSES[@]} == 0 )); then
        echo "  ✅  No full filesystem found."
        return 0
    fi
    for c in "${CAUSES[@]}"; do
        case "$c" in
            tmpfs:*)
                echo "  ❌  ${c#tmpfs:} is a full tmpfs (RAM-backed)${root_free:+; $root_free}: the cause is the tmpfs, not the disk. Resizing the WSL disk will not help." ;;
            rootfs:/)
                echo "  ❌  / is full. Delete data, or if its size equals the virtual-disk maximum, resize the disk (WSL virtual disk reached its configured maximum)." ;;
            rootfs:*)
                echo "  ❌  ${c#rootfs:} lives on a full disk filesystem. Delete data, or resize the virtual disk." ;;
            windrive:*)
                echo "  ❌  ${c#windrive:} (Windows host drive) is full: the virtual disk file cannot grow even though / may look fine. Free space on the host drive." ;;
        esac
    done
}

annotate() {
    case "$1" in
        pytest-of-*) echo "pytest temp dirs: usually safe to delete" ;;
        playwright-*|.playwright*|ms-playwright*) echo "Playwright browser/profile scratch: regenerates" ;;
        node-compile-cache|v8-compile-cache*) echo "Node compile cache: regenerates" ;;
        uv|uv-*|.uv*) echo "uv cache: regenerates" ;;
        npm-*|.npm|_npx|npx-*) echo "npm cache: regenerates" ;;
        claude-*|codex-*|agy-*|copilot-*) echo "agent session scratch: usually safe once the session ended" ;;
        tmp.*|tmp[A-Za-z0-9_]*) echo "anonymous temp dir: check age; stale ones are usually safe to delete" ;;
        *) echo "" ;;
    esac
}

SAFE_RM=()

list_largest() {
    local dir="$1" now line kb path name owner mtime age note
    command -v du >/dev/null 2>&1 || { echo "  ℹ️   $dir: skipped (du not found)"; return 0; }
    now="$(date +%s)"
    echo
    echo "==> Largest entries under $dir"
    local out
    out="$(timeout "$TMP_DU_TIMEOUT" du -xk --max-depth=1 -- "$dir" 2>/dev/null || true)"
    if [[ -z "$out" ]]; then
        echo "  ℹ️   skipped (du returned nothing within ${TMP_DU_TIMEOUT}s)"
        return 0
    fi
    while IFS=$'\t' read -r kb path; do
        [[ "$path" == "$dir" ]] && continue
        name="${path##*/}"
        owner="$(stat -c %U -- "$path" 2>/dev/null || echo '?')"
        mtime="$(stat -c %Y -- "$path" 2>/dev/null || echo "$now")"
        age=$(( (now - mtime) / 86400 ))
        note="$(annotate "$name")"
        printf "  %8s  %-8s %4sd  %s%s\n" "$(human $((kb * 1024)))" "$owner" "$age" "$path" "${note:+  [$note]}"
        if [[ -n "$note" ]] && (( kb >= TMP_BIG_MIB * 1024 && age >= TMP_STALE_DAYS )) && [[ "$owner" == "$(id -un)" ]]; then
            SAFE_RM+=("$path")
        fi
    done < <(printf '%s\n' "$out" | sort -rn | head -n "$((TMP_TOP_N + 1))")
}

# Where does the /tmp mount come from? unit | fstab | none | unknown
tmp_mount_source() {
    if grep -qsE '^[[:space:]]*[^#[:space:]][^[:space:]]*[[:space:]]+/tmp[[:space:]]' "$FSTAB_PATH" 2>/dev/null; then
        echo fstab
        return
    fi
    if ! command -v findmnt >/dev/null 2>&1; then
        echo unknown
        return
    fi
    local fstype
    fstype="$(findmnt -no FSTYPE -T "$TMP_ROOT_DIR" 2>/dev/null || true)"
    if [[ "$fstype" == "tmpfs" ]] && [[ "$(findmnt -no TARGET -T "$TMP_ROOT_DIR" 2>/dev/null)" == "/tmp" ]]; then
        echo unit
    else
        echo none
    fi
}

print_fixes() {
    local has_disk=0 has_win=0 c
    for c in "${CAUSES[@]:-}"; do
        case "$c" in
            rootfs:*) has_disk=1 ;;
            windrive:*) has_win=1 ;;
        esac
    done
    echo
    echo "==> Fixes (printed only; nothing is run for you)"
    if (( ${#SAFE_RM[@]} > 0 )); then
        echo "  1. Free space now (regenerable entries above, yours, >= ${TMP_BIG_MIB}M, untouched >= ${TMP_STALE_DAYS}d):"
        local p
        for p in "${SAFE_RM[@]}"; do
            printf "       rm -rf -- %q\n" "$p"
        done
    else
        echo "  1. Free space now: no large regenerable entry found; remove stale directories you recognise."
    fi
    if command -v docker >/dev/null 2>&1; then
        echo "     Docker build cache (not under /tmp): docker system df"
    fi

    echo "  2. Point heavy tools at disk (no system change):"
    echo "       export TMPDIR=\"\$HOME/.cache/tmp\"; mkdir -p \"\$TMPDIR\"    # add to ~/.zshrc"
    echo "       pytest --basetemp=\"\$HOME/.cache/pytest-tmp\""
    echo "       export CLAUDE_CODE_TMPDIR=\"\$HOME/.cache/tmp\"            # Claude Code"

    local src
    src="$(tmp_mount_source)"
    echo "  3. Make /tmp live on disk, or enlarge the tmpfs (needs a reboot; mount source: $src):"
    case "$src" in
        unit)
            echo "       sudo systemctl mask tmp.mount && sudo reboot          # /tmp on disk"
            echo "     or keep a tmpfs and enlarge it (uses RAM and swap; keep the increase small):"
            echo "       sudo mkdir -p /etc/systemd/system/tmp.mount.d"
            # shellcheck disable=SC2028  # a command for the user to copy: the \n is for their printf
            echo "       printf '[Mount]\\nOptions=mode=1777,strictatime,nosuid,nodev,size=<N>G\\n' | sudo tee /etc/systemd/system/tmp.mount.d/override.conf"
            echo "       sudo systemctl daemon-reload && sudo reboot" ;;
        fstab)
            echo "       /tmp is mounted from $FSTAB_PATH: edit that line (remove it for on-disk /tmp, or raise size=<N>G), then reboot." ;;
        none)
            echo "       /tmp is not a separate tmpfs mount here; nothing to change." ;;
        *)
            echo "       Mount source unknown (findmnt missing). Inspect: grep /tmp $FSTAB_PATH; systemctl cat tmp.mount" ;;
    esac

    if (( has_disk )); then
        echo "  4. Root filesystem or virtual disk full: free data, or from Windows PowerShell with WSL shut down (WSL 2.5+):"
        echo "       wsl --shutdown"
        echo "       wsl --manage <distro> --resize <size>"
    fi
    if (( has_win )); then
        echo "  4. Windows host drive full: free space on the host drive (visible as df -h $TMP_WIN_DRIVE)."
    fi
    echo "  Note: the WSL virtual disk does not shrink after deletes; reclaim host space with:"
    echo "       wsl --manage <distro> --set-sparse true"
}

mode=check
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check|-c) mode=check; shift ;;
        --analyse|--analyze|-a) mode=analyse; shift ;;
        --help|-h) show_usage; exit 0 ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

rc=0
check_volumes || rc=1

if [[ "$mode" == "analyse" ]]; then
    print_causes
    while IFS= read -r d; do
        list_largest "$d"
    done < <(temp_dirs)
    print_fixes
elif (( rc != 0 )); then
    print_causes
    echo "  ↳ details and fixes: rigz tool tmp -a"
fi

exit "$rc"
