#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"

# modules/tool-phone/phone.sh
# Copies or mirrors a phone folder (DCIM/Camera) to this computer over SFTP with rclone.
#
# The phone runs an SFTP server app (no rsync, no shell), so rclone talks plain SFTP. Each run
# is stateless: the phone's address comes from a profile outside the repository, the login is
# read from 1Password for that run, and rclone gets it through its environment. No rclone.conf
# is written, and the password is in no argument, file, log or output. Nothing is ever written
# to the phone: it is only the source.
#
# Every run is a preview unless --apply is given. Copy compares by name and size
# (--size-only): --ignore-existing would keep a file that an earlier interrupted copy left
# truncated. Mirror deletes on this computer and needs --apply plus --allow-delete.
#
# Exit: 0 done or nothing to do, 1 failure (a check that found files of another size included),
#       2 wrong usage or profile, 3 phone not reachable, 4 login refused, not readable from
#       1Password, or another host key than the pinned one, 130/143 interrupted.

# This file is carried unchanged to the sibling repositories. What differs per operating
# system (destination paths, mounted volumes, PATH) is in modules/tool-phone/lib/phone-platform.sh, which
# each repository writes for itself and which is sourced first: on a system whose stock bash is
# too old it re-runs this script under a newer one, before any bash 4 syntax is read.
# shellcheck source=modules/tool-phone/lib/phone-platform.sh
source "$RIGZ_ROOT/modules/tool-phone/lib/phone-platform.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/op-helpers.sh
source "$RIGZ_LIB/op-helpers.sh"
phone_platform_init

# Paths; each can be overridden through the environment (the tests do).
PROFILES_FILE="${RIGZ_PHONE_PROFILES:-${XDG_CONFIG_HOME:-$HOME/.config}/rigz/phones.json}"
STATE_DIR="${RIGZ_PHONE_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/rigz/modules/tool-phone}"
# Test seams: the commands that answer "is this volume mounted" (<dir>) and "does the phone
# answer" (<host> <port>), the free bytes of the destination, and the seconds between two
# looks at the phone during a transfer.
MOUNT_CHECK_CMD="${RIGZ_PHONE_MOUNT_CHECK_CMD:-}"
PROBE_CMD="${RIGZ_PHONE_PROBE_CMD:-}"
FREE_BYTES_OVERRIDE="${RIGZ_PHONE_FREE_BYTES:-}"
WATCH_INTERVAL_S="${RIGZ_PHONE_WATCH_INTERVAL:-20}"
# The rclone program; the tests point it at a stub or at a name that does not exist.
RCLONE_BIN="${RIGZ_PHONE_RCLONE:-rclone}"

# Tuned for an Android SFTP server app over Wi-Fi; checked on rclone 1.76.1.
PROBE_TIMEOUT_S=3
# The first directory listing of a large camera folder can stall well past 10 s.
RCLONE_TUNING=(--contimeout 60s --timeout 60s --checkers 2 --retries 3 --low-level-retries 10)
# A mirror that would delete more than this share of the local files needs --force.
MAX_DELETE_PCT=50
# A transfer is stopped with exit 4 after this many looks in a row found the phone gone.
WATCH_MISSES=3

show_usage() {
    cat <<'EOF'
Usage: rigz tool phone [OPTIONS]

Copy or mirror a phone folder (for example DCIM/Camera) to this computer over SFTP with rclone.
Every run is a preview and changes nothing until you add --apply. Nothing is written to the phone.

Modes:
      --copy            Copy files that are missing here or have another size (default)
  -m, --mirror          Make the local folder match the phone, deletions included
  -c, --check           Diagnose: rclone, profile, destination, phone, login, size mismatches, leftovers
  -l, --list            List the phone profiles and whether each phone answers
      --add <name>      Create a profile (asks for the values that the options below do not give)
      --pin             Read the phone's SSH host key and pin it in the profile

Options:
  -p, --profile <name>  Phone profile to use (not needed when only one exists)
  -a, --apply           Execute; without it nothing is copied or deleted
      --allow-delete    Let --mirror --apply delete local files
      --force           Let --mirror delete more than half of the local files; let --add replace a profile
  -j, --json            Print one JSON object on stdout and never prompt (for scripts and agents)
  -h, --help            Show this help message

Options for --add:
      --host <addr>     Phone address            --port <n>        SFTP port (default 2222)
      --remote <path>   Folder on the phone      --dest <path>     Local folder
      --op-user <ref>   op:// reference of the user name
      --op-pass <ref>   op:// reference of the password
      --op-account <addr>  1Password account address (needed when the vault is in several accounts)
      --transfers <n>   Parallel transfers, 1-8 (default 2; use 1 when two phones sync at once)

Profiles: ~/.config/rigz/phones.json (addresses and op:// references, never a password).
Logs: ~/.local/state/rigz/modules/tool-phone/<name>-rclone.log (live, JSON lines) and runs.log (one line per run).
Exit codes: 0 done or nothing to do, 1 failure, 2 wrong usage, 3 a person must act (the login
            was refused, or it cannot be read from 1Password), 4 refused by the state (the phone
            is not reachable, or its host key changed), 130/143 interrupted.
EOF
    printf 'Destination examples: %s\n' "$(phone_dest_example)"
}

MODE="copy"
# 1 once the options are read: a run that never got that far is not a copy run to log.
PARSED=0
NAME=""
APPLY=0
ALLOW_DELETE=0
FORCE=0
JSON=0
ADD_NAME=""
ADD_OPTS=""
A_HOST="" A_PORT="" A_REMOTE="" A_DEST="" A_OP_USER="" A_OP_PASS="" A_OP_ACCOUNT="" A_TRANSFERS=""
LOG_FILE=""

# --json decides how a usage error is reported, so it is looked for before the options are read.
for arg in "$@"; do
    [[ "$arg" == "-j" || "$arg" == "--json" ]] && JSON=1
done

if ! command -v jq &>/dev/null; then
    if [[ "$JSON" -eq 1 ]]; then
        printf '{"ok":false,"mode":"","profile":"","exit":1,"error":"jq-missing","message":"jq is required but was not found","hint":"brew install jq","log":null}\n'
    else
        printf '  ❌  jq is required but was not found\n      Install it with: brew install jq\n' >&2
    fi
    exit 1
fi

WORK="$(mktemp -d)"
STARTED="$(date +%s)"
CHILD_PID=""
WATCH_PID=""
WATCH=0
CHILD_RC=0
INTERRUPTED=""
LOCK_DIR=""

cleanup() {
    local pid
    # Whatever this script started (rclone, the watcher) ends with it: rclone must never go on
    # as an orphan that still holds the login in its environment.
    for pid in $(jobs -p); do kill "$pid" 2>/dev/null; done
    # The lock is removed only by the run that holds it.
    if [[ -n "$LOCK_DIR" && "$(sed -n 1p "$LOCK_DIR/pid" 2>/dev/null)" == "$$" ]]; then rm -rf "$LOCK_DIR"; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# A signal while rclone runs stops rclone; the mode then reports what was done so far.
# A signal at any other time ends the run at once: nothing may start after it.
on_signal() {
    INTERRUPTED="$1"
    if [[ -n "$CHILD_PID" ]]; then
        kill -TERM "$CHILD_PID" 2>/dev/null
        return 0
    fi
    interrupted
}
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
trap 'on_signal HUP' HUP

# Text for people goes to stdout, or to stderr with --json so stdout holds only the JSON object.
say() {
    if [[ "$JSON" -eq 1 ]]; then
        printf '%s\n' "$*" >&2
    else
        printf '%s\n' "$*"
    fi
}

# One line per copy or mirror run in the state directory: what ran and how it ended, never a secret.
log_run() {
    mkdir -p "$STATE_DIR" 2>/dev/null || return 0
    jq -c --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '. + {time: $time}' <<<"$1" >> "$STATE_DIR/runs.log" 2>/dev/null || true
}

# finish <exit> [<json object with more fields>]
# Every mode ends here: the object always has ok, mode, profile, exit, error and log.
finish() {
    local code="$1" extra="${2:-}" obj
    trap '' INT TERM HUP
    [[ -n "$extra" ]] || extra='{}'
    obj="$(jq -cn --argjson exit "$code" --arg mode "$MODE" --arg profile "$NAME" --arg log "$LOG_FILE" --argjson extra "$extra" \
        '{ok: ($exit == 0), mode: $mode, profile: $profile, exit: $exit, error: null, log: (if $log == "" then null else $log end)} + $extra')"
    if [[ "$JSON" -eq 1 ]]; then printf '%s\n' "$obj"; fi
    if [[ "$PARSED" -eq 1 && ( "$MODE" == "copy" || "$MODE" == "mirror" ) ]]; then log_run "$obj"; fi
    exit "$code"
}

# fail <exit> <key> <message> [hint] [<json object with more fields>]
fail() {
    local code="$1" key="$2" message="$3" hint="${4:-}" extra="${5:-}"
    [[ -n "$extra" ]] || extra='{}'
    if [[ "$JSON" -ne 1 ]]; then
        printf '  ❌  %s\n' "$message" >&2
        if [[ -n "$hint" ]]; then printf '      %s\n' "$hint" >&2; fi
    fi
    finish "$code" "$(jq -cn --arg error "$key" --arg message "$message" --arg hint "$hint" --argjson extra "$extra" \
        '$extra + {error: $error, message: $message, hint: $hint}')"
}

# interrupted [<json object with more fields>]: a signal ended the run.
interrupted() {
    local code=130
    [[ "$INTERRUPTED" == "INT" ]] || code=143
    fail "$code" "interrupted" "Interrupted; nothing is running any more" "Run the same command again: finished files are skipped." "${1:-}"
}

usage_error() {
    [[ "$JSON" -eq 1 ]] || show_usage >&2
    fail 2 "usage" "$1" "See: rigz tool phone -h"
}

need_value() {
    [[ $# -ge 2 && -n "${2:-}" ]] || usage_error "$1 needs a value"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --copy) MODE="copy" ;;
        -m|--mirror) MODE="mirror" ;;
        -c|--check) MODE="check" ;;
        -l|--list) MODE="list" ;;
        --pin) MODE="pin" ;;
        --add) need_value "$@"; MODE="add"; ADD_NAME="$2"; shift ;;
        -p|--profile) need_value "$@"; NAME="$2"; shift ;;
        -a|--apply) APPLY=1 ;;
        --allow-delete) ALLOW_DELETE=1 ;;
        --force) FORCE=1 ;;
        -j|--json) JSON=1 ;;
        --host) need_value "$@"; A_HOST="$2"; ADD_OPTS="$1"; shift ;;
        --port) need_value "$@"; A_PORT="$2"; ADD_OPTS="$1"; shift ;;
        --remote) need_value "$@"; A_REMOTE="$2"; ADD_OPTS="$1"; shift ;;
        --dest) need_value "$@"; A_DEST="$2"; ADD_OPTS="$1"; shift ;;
        --op-user) need_value "$@"; A_OP_USER="$2"; ADD_OPTS="$1"; shift ;;
        --op-pass) need_value "$@"; A_OP_PASS="$2"; ADD_OPTS="$1"; shift ;;
        --op-account) need_value "$@"; A_OP_ACCOUNT="$2"; ADD_OPTS="$1"; shift ;;
        --transfers) need_value "$@"; A_TRANSFERS="$2"; ADD_OPTS="$1"; shift ;;
        -h|--help) show_usage; exit 0 ;;
        *) usage_error "Unknown argument: $1" ;;
    esac
    shift
done

# An option that only --add reads would otherwise be dropped without a word: a run with
# --dest would write into the profile's folder and report success.
if [[ -n "$ADD_OPTS" && "$MODE" != "add" ]]; then
    usage_error "$ADD_OPTS only works with --add; a run always uses the values of the profile"
fi
PARSED=1

human_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B K M G T", u, " "); i = 1
        while (b >= 1024 && i < 5) { b /= 1024; i++ }
        printf (i == 1 ? "%d%s" : "%.1f%s"), b, u[i]
    }'
}

# ---------------------------------------------------------------------------
# Profiles
# ---------------------------------------------------------------------------

# Called once before any mode: a broken file is reported here, not from inside a $(...) that
# would swallow the message.
check_profiles_file() {
    [[ -s "$PROFILES_FILE" ]] || return 0
    jq -e 'type == "object" and all(.[]; type == "object")' "$PROFILES_FILE" >/dev/null 2>&1 \
        || fail 2 "profiles-invalid" "$PROFILES_FILE is not a JSON object of profile objects" "Fix the file, or move it away and run: rigz tool phone --add <name>"
    jq -e 'all(.[]; (.exclude == null) or ((.exclude | type) == "array" and all(.exclude[]; type == "string")))' "$PROFILES_FILE" >/dev/null 2>&1 \
        || fail 2 "profile-invalid" "In $PROFILES_FILE, \"exclude\" must be a list of patterns, for example [\".trashed-*\"]" "An empty list [] leaves nothing out."
}

profiles_json() {
    if [[ -s "$PROFILES_FILE" ]]; then
        jq -c '.' "$PROFILES_FILE"
    else
        printf '{}\n'
    fi
}

# The remote folder without leading or trailing slashes. Empty means the storage root, which
# an Android SFTP server often cannot list (opendir hangs), so it is refused.
normalize_remote() {
    local remote="$1"
    while [[ "$remote" == /* ]]; do remote="${remote#/}"; done
    while [[ "$remote" == */ ]]; do remote="${remote%/}"; done
    printf '%s' "$remote"
}

ALL_PROFILES='{}'
P_HOST="" P_PORT="" P_REMOTE="" P_DEST="" P_OP_USER="" P_OP_PASS="" P_OP_ACCOUNT="" P_TRANSFERS="" P_HOST_KEYS=""
# rclone --exclude flags of the profile. Without an "exclude" list in the profile, Android's
# trash (.trashed-*: photos deleted on the phone, kept for 30 days) and files still being
# written (.pending-*) are left out.
FILTERS=()

# validate_fields: checks the P_* values; fails with exit 2 and names the field.
validate_fields() {
    local where="$1"
    [[ -n "$P_HOST" && "$P_HOST" =~ ^[A-Za-z0-9._:-]+$ ]] \
        || fail 2 "profile-invalid" "$where: host '$P_HOST' is not a host name or address"
    [[ "$P_PORT" =~ ^[0-9]{1,5}$ ]] || fail 2 "profile-invalid" "$where: port '$P_PORT' is not a port number"
    # 10#: a leading zero would make bash read the number as octal.
    P_PORT=$((10#$P_PORT))
    if (( P_PORT < 1 || P_PORT > 65535 )); then
        fail 2 "profile-invalid" "$where: port '$P_PORT' is not a port number"
    fi
    [[ -n "$P_REMOTE" ]] \
        || fail 2 "remote-root" "$where: the folder on the phone is empty or '/'" "Name a folder such as DCIM/Camera: listing the storage root of the phone hangs."
    [[ -n "$P_DEST" && "$P_DEST" == /* ]] \
        || fail 2 "profile-invalid" "$where: destination '$P_DEST' is not an absolute path" "Use a path such as $(phone_dest_example)."
    # A mirror makes the destination equal to the phone folder: it must be a folder of its own.
    if [[ "$P_DEST" == "/" || "$P_DEST" == "${HOME%/}" || "$P_DEST" == "$(phone_dest_volume "$P_DEST")" ]]; then
        fail 2 "profile-invalid" "$where: destination '$P_DEST' is a whole disk or the home folder" "Name a folder of its own for the phone, for example $P_DEST/Phone."
    fi
    [[ "$P_OP_USER" == op://* && "$P_OP_PASS" == op://* ]] \
        || fail 2 "profile-invalid" "$where: opUser and opPass must be op://<vault>/<item>/<field> references"
    [[ "$P_TRANSFERS" =~ ^[1-8]$ ]] \
        || fail 2 "profile-invalid" "$where: transfers '$P_TRANSFERS' is not a number from 1 to 8"
}

# Two phones writing into one folder would overwrite each other's files of the same name, and
# a mirror of one would delete the files of the other. A folder inside the other is the same risk.
refuse_shared_dest() {
    local name="$1" dest="$2" other other_dest
    while IFS= read -r other; do
        [[ -z "$other" || "$other" == "$name" ]] && continue
        other_dest="$(phone_normalize_dest "$(jq -r --arg n "$other" '.[$n].dest // ""' <<<"$ALL_PROFILES")")"
        [[ -n "$other_dest" ]] || continue
        # Compared without case: Windows drives and macOS disks do not tell "Photos" from "photos".
        if [[ "${other_dest,,}/" == "${dest,,}/"* || "${dest,,}/" == "${other_dest,,}/"* ]]; then
            fail 2 "dest-shared" "Profiles '$name' and '$other' share a destination ($dest and $other_dest)" "Give each phone its own folder, not one inside the other."
        fi
    done < <(jq -r 'keys[]' <<<"$ALL_PROFILES")
}

load_profile() {
    local count names p pattern
    count="$(jq 'length' <<<"$ALL_PROFILES")"
    names="$(jq -r 'keys | join(", ")' <<<"$ALL_PROFILES")"
    if [[ "$count" -eq 0 ]]; then
        fail 2 "no-profile" "No phone profile exists yet" "Create one with: rigz tool phone --add <name>"
    fi
    if [[ -z "$NAME" ]]; then
        if [[ "$count" -gt 1 ]]; then
            fail 2 "name-needed" "Several phone profiles exist ($names)" "Choose one with: rigz tool phone -p <name>"
        fi
        NAME="$(jq -r 'keys[0]' <<<"$ALL_PROFILES")"
    fi
    if [[ "$(jq --arg n "$NAME" 'has($n)' <<<"$ALL_PROFILES")" != "true" ]]; then
        fail 2 "unknown-profile" "No phone profile named '$NAME' (known: $names)" "Create it with: rigz tool phone --add $NAME"
    fi
    p="$(jq -c --arg n "$NAME" '.[$n]' <<<"$ALL_PROFILES")"
    P_HOST="$(jq -r '.host // ""' <<<"$p")"
    P_PORT="$(jq -r '.port // 2222' <<<"$p")"
    P_REMOTE="$(normalize_remote "$(jq -r '.remote // ""' <<<"$p")")"
    P_DEST="$(phone_normalize_dest "$(jq -r '.dest // ""' <<<"$p")")"
    P_OP_USER="$(jq -r '.opUser // ""' <<<"$p")"
    P_OP_PASS="$(jq -r '.opPass // ""' <<<"$p")"
    P_OP_ACCOUNT="$(jq -r '.opAccount // ""' <<<"$p")"
    P_TRANSFERS="$(jq -r '.transfers // 2' <<<"$p")"
    P_HOST_KEYS="$(jq -r '.hostKeys // ""' <<<"$p")"
    FILTERS=()
    while IFS= read -r pattern; do
        [[ -n "$pattern" ]] && FILTERS+=(--exclude "$pattern")
    done < <(jq -r '(.exclude // [".trashed-*", ".pending-*"])[]' <<<"$p")
    validate_fields "Profile '$NAME'"
    refuse_shared_dest "$NAME" "$P_DEST"
    # The live rclone log of this profile: a long run can be followed there.
    if mkdir -p "$STATE_DIR" 2>/dev/null; then
        LOG_FILE="$STATE_DIR/$NAME-rclone.log"
    else
        LOG_FILE="$WORK/rclone.log"
    fi
}

write_profiles() {
    local dir
    dir="$(dirname "$PROFILES_FILE")"
    mkdir -p "$dir"
    printf '%s\n' "$1" | jq '.' > "$PROFILES_FILE.tmp"
    chmod 600 "$PROFILES_FILE.tmp"
    mv "$PROFILES_FILE.tmp" "$PROFILES_FILE"
}

# Only one run at a time may write into a profile's folder: a second one would copy the same
# files again, and a cleanup would delete the .partial files of the transfer that is running.
# The lock is a directory (mkdir is atomic everywhere; flock does not exist on macOS) with two
# files, "pid" for this script and "child" for its rclone: line 1 the process id, line 2 its
# start time, so a process id that the system gave to another program later does not count.

# proc_started <pid>: when the process started; empty when there is no such process.
proc_started() {
    LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//; s/ *$//' || true
}

write_lock_file() { # <file> <pid>
    printf '%s\n%s\n' "$2" "$(proc_started "$2")" > "$1"
}

# lock_holder <lock dir>: prints the process id of a live holder, or nothing.
lock_holder() {
    local dir="$1" f pid started now
    for f in "$dir/pid" "$dir/child"; do
        pid="$(sed -n 1p "$f" 2>/dev/null || true)"
        started="$(sed -n 2p "$f" 2>/dev/null || true)"
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        now="$(proc_started "$pid")"
        if [[ -n "$now" && ( -z "$started" || "$started" == "$now" ) ]]; then
            printf '%s' "$pid"
            return 0
        fi
    done
    # A lock directory made a moment ago whose "pid" file is not written yet has a holder.
    if [[ -d "$dir" && ! -e "$dir/pid" && -n "$(find "$dir" -maxdepth 0 -mmin -1 2>/dev/null)" ]]; then
        printf '%s' "?"
    fi
    return 0
}

lock_busy() { # <holder> <lock dir>
    fail 1 "busy" "Another rigz tool phone run is working on profile '$NAME'${1:+ (process $1)}" \
        "Wait for it, or follow it in $STATE_DIR/$NAME-rclone.log. If no such run exists, remove $2"
}

lock_profile() {
    local dir="$STATE_DIR/$NAME.lock" guard holder
    guard="$dir.takeover"
    mkdir -p "$STATE_DIR" 2>/dev/null || return 0
    if ! mkdir "$dir" 2>/dev/null; then
        # The lock exists. Only one run at a time may decide that it is stale and replace it:
        # two runs doing so at once would each remove the other's new lock.
        if [[ -n "$(find "$guard" -maxdepth 0 -mmin +1 2>/dev/null)" ]]; then rmdir "$guard" 2>/dev/null || true; fi
        mkdir "$guard" 2>/dev/null || lock_busy "" "$dir"
        holder="$(lock_holder "$dir")"
        if [[ -n "$holder" ]]; then
            rmdir "$guard" 2>/dev/null || true
            lock_busy "${holder#\?}" "$dir"
        fi
        rm -rf "$dir"
        if ! mkdir "$dir" 2>/dev/null; then
            rmdir "$guard" 2>/dev/null || true
            lock_busy "" "$dir"
        fi
        write_lock_file "$dir/pid" "$$"
        rmdir "$guard" 2>/dev/null || true
    else
        write_lock_file "$dir/pid" "$$"
    fi
    LOCK_DIR="$dir"
}

# run_active: another run holds the lock of this profile right now.
run_active() {
    [[ -n "$(lock_holder "$STATE_DIR/$NAME.lock")" ]]
}

# ---------------------------------------------------------------------------
# Destination, phone, login
# ---------------------------------------------------------------------------

volume_mounted() {
    if [[ -n "$MOUNT_CHECK_CMD" ]]; then
        $MOUNT_CHECK_CMD "$1"
        return
    fi
    phone_volume_mounted "$1"
}

# A removable volume that is not mounted is a plain directory on the system disk: writing
# there would fill that disk and leave nothing on the volume.
check_dest() {
    local volume
    volume="$(phone_dest_volume "$P_DEST")"
    if [[ -n "$volume" ]] && ! volume_mounted "$volume"; then
        fail 1 "dest-not-mounted" "$volume is not a mounted volume, so $P_DEST would be written to the system disk" "$(phone_mount_hint "$volume")"
    fi
    if [[ -e "$P_DEST" ]]; then
        [[ -d "$P_DEST" ]] || fail 1 "dest-not-dir" "Destination $P_DEST exists and is not a folder"
        [[ -w "$P_DEST" ]] || fail 1 "dest-read-only" "Destination $P_DEST is not writable"
    fi
}

# Free bytes where the destination is (or will be); empty when it cannot be read.
free_bytes() {
    local dir="$P_DEST" kb
    if [[ -n "$FREE_BYTES_OVERRIDE" ]]; then
        printf '%s' "$FREE_BYTES_OVERRIDE"
        return 0
    fi
    while [[ ! -d "$dir" && "$dir" != "/" ]]; do dir="$(dirname "$dir")"; done
    # The available blocks are the field before the capacity ("42%"): the file system and the
    # mount point can both hold spaces (/Volumes/My Disk), so no fixed field number is right.
    kb="$(df -Pk -- "$dir" 2>/dev/null | awk 'NR == 2 { for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+%$/) { print $(i - 1); exit } }')"
    if [[ "$kb" =~ ^[0-9]+$ ]]; then printf '%s' "$((kb * 1024))"; fi
    return 0
}

phone_answers() {
    local host="$1" port="$2"
    if [[ -n "$PROBE_CMD" ]]; then
        $PROBE_CMD "$host" "$port"
        return
    fi
    _op_timeout "$PROBE_TIMEOUT_S" bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$host" "$port" 2>/dev/null
}

UNREACHABLE_HINT="Check: the phone is awake and unlocked, on the same Wi-Fi, and the SFTP server app is running."

require_phone() {
    phone_answers "$P_HOST" "$P_PORT" \
        || fail 4 "unreachable" "The phone does not answer at $P_HOST:$P_PORT within ${PROBE_TIMEOUT_S}s" "$UNREACHABLE_HINT"
}

require_rclone() {
    command -v "$RCLONE_BIN" &>/dev/null \
        || fail 1 "rclone-missing" "rclone is required but was not found" "Install it with: brew install rclone (or: rigz apps bundle -i)"
}

warn_unpinned() {
    [[ -n "$P_HOST_KEYS" ]] && return 0
    say "  ⚠️  The phone's SSH host key is not pinned, so the device at $P_HOST is not verified before the login is sent (pin it: rigz tool phone -p $NAME --pin)"
}

# Reads the login from 1Password into SFTP_USER and SFTP_PASS_OBSCURED. The password stays in
# a shell variable for the shortest time and is handed to rclone obscured, through stdin.
# Somebody has to approve the read: without a terminal it is asked for once, not retried.
SFTP_USER="" SFTP_PASS_OBSCURED=""
read_login() {
    command -v op &>/dev/null \
        || fail 3 "op-missing" "The 1Password CLI (op) was not found, so the login cannot be read" "Check it with: rigz tool op -c"
    local pass="" wait_s=120 retries=1 reason=""
    if [[ "$JSON" -eq 1 || ! -t 0 ]]; then
        wait_s=45
        retries=0
    fi
    say "  → Reading the login from 1Password (approve the prompt on this computer)..."
    SFTP_USER="$(OP_ACCOUNT_FULL="${P_OP_ACCOUNT:-${OP_ACCOUNT_FULL:-}}" op_read_with_retry "$P_OP_USER" "$wait_s" "$retries" 2>"$WORK/op.err")" || SFTP_USER=""
    if [[ -n "$SFTP_USER" ]]; then
        pass="$(OP_ACCOUNT_FULL="${P_OP_ACCOUNT:-${OP_ACCOUNT_FULL:-}}" op_read_biometric "$P_OP_PASS" "$wait_s" 2>"$WORK/op.err")" || pass=""
    fi
    [[ -z "$INTERRUPTED" ]] || interrupted
    if [[ -z "$SFTP_USER" || -z "$pass" ]]; then
        # The helper names the reference that failed, never a value.
        reason="$(awk 'NR == 1 { sub(/^[a-z_-]+: /, ""); print }' "$WORK/op.err" 2>/dev/null | cut -c1-160)"
        fail 3 "op-read-failed" "Could not read the login from 1Password${reason:+ ($reason)}" \
            "Somebody must approve the 1Password prompt. Check each reference with: rigz tool op -V '<op://...>' (it prints only the length). Set opAccount in the profile when the vault is in several accounts."
    fi
    SFTP_PASS_OBSCURED="$(printf '%s' "$pass" | "$RCLONE_BIN" obscure - 2>/dev/null)" || SFTP_PASS_OBSCURED=""
    pass=""
    [[ -n "$SFTP_PASS_OBSCURED" ]] || fail 1 "obscure-failed" "rclone could not take the password (rclone obscure failed)"
}

# Looks at the phone while rclone transfers. A phone that fell asleep makes every remaining
# file fail one slow timeout after the other, so after a few misses in a row rclone is stopped.
watch_phone() {
    local pid="$1" misses=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep "$WATCH_INTERVAL_S"
        kill -0 "$pid" 2>/dev/null || break
        if phone_answers "$P_HOST" "$P_PORT"; then
            misses=0
            continue
        fi
        misses=$((misses + 1))
        if [[ "$misses" -ge "$WATCH_MISSES" ]]; then
            : > "$WORK/phone-lost"
            kill -TERM "$pid" 2>/dev/null || true
            break
        fi
    done
    return 0
}

# phone_rclone <stdout file> <stderr file> <rclone args...> -> sets CHILD_RC
# Runs rclone against the phone and waits for it. The connection is described through the
# environment of that one process: nothing about it is in the arguments, and no config file is
# read or written. rclone runs as a child, so a signal handler or the watcher can stop it.
phone_rclone() {
    local out="$1" err="$2"
    shift 2
    [[ -z "$INTERRUPTED" ]] || interrupted
    (
        export RCLONE_SFTP_HOST="$P_HOST" RCLONE_SFTP_PORT="$P_PORT" RCLONE_SFTP_USER="$SFTP_USER" \
            RCLONE_SFTP_PASS="$SFTP_PASS_OBSCURED" RCLONE_SFTP_SHELL_TYPE="none" RCLONE_SFTP_DISABLE_HASHCHECK="true"
        if [[ -n "$P_HOST_KEYS" ]]; then
            export RCLONE_SFTP_HOST_KEYS="$P_HOST_KEYS"
        else
            export RCLONE_SFTP_KNOWN_HOSTS_FILE="none"
        fi
        exec "$RCLONE_BIN" "$@" --config ""
    ) >"$out" 2>"$err" &
    CHILD_PID=$!
    if [[ -n "$LOCK_DIR" ]]; then write_lock_file "$LOCK_DIR/child" "$CHILD_PID" 2>/dev/null || true; fi
    if [[ "$WATCH" -eq 1 ]]; then
        # Without this script's output: the watcher may outlive the run by one sleep, and
        # must not hold it open.
        ( watch_phone "$CHILD_PID" ) >/dev/null 2>&1 &
        WATCH_PID=$!
    fi
    CHILD_RC=0
    wait "$CHILD_PID" || CHILD_RC=$?
    # A trapped signal ends the wait early; the handler has stopped rclone, so wait for its end.
    if [[ -n "$INTERRUPTED" ]]; then
        wait "$CHILD_PID" 2>/dev/null || true
    fi
    CHILD_PID=""
    if [[ -n "$WATCH_PID" ]]; then
        kill "$WATCH_PID" 2>/dev/null || true
        wait "$WATCH_PID" 2>/dev/null || true
        WATCH_PID=""
    fi
}

SRC() { printf ':sftp:%s' "$P_REMOTE"; }

# The error messages rclone logged, in their order, each once, at most <n>, each cut to 200
# characters. The user name that rclone puts into sftp:// addresses is taken out, and so is
# rclone's remarks about its attempts and retries, which say nothing about the cause.
log_errors() {
    jq -Rrn --argjson n "$2" '[inputs | fromjson? | objects | select(.level == "error" or .level == "critical") | (.msg // "")
            | select(test("not attempting retries|^Attempt [0-9]+/[0-9]+ failed") | not) | gsub("\n"; " ") | gsub("sftp://[^@/ ]*@"; "sftp://") | .[0:200]]
        | reduce .[] as $m ([]; if index($m) then . else . + [$m] end) | .[0:$n][]' "$1" 2>/dev/null || true
}

# Turns a failed rclone run into the right exit code, from the JSON log it wrote. The path of
# the destination is taken out first: a folder named "geoff" or "pinned" must not decide it.
classify_failure() {
    local log="$1" extra="${2:-}" text
    text="$(log_errors "$log" 20)"
    text="${text//"$P_DEST"/<destination>}"
    if grep -qiE 'unable to authenticate|no supported methods remain|handshake failed: ssh: permission denied' <<<"$text"; then
        fail 3 "login-refused" "The phone refused the login" "Check the user name and password of the item in 1Password, and the user configured in the SFTP server app." "$extra"
    fi
    if grep -qiE 'host key (mismatch|.*not match)|knownhosts|key is unknown|key mismatch' <<<"$text"; then
        fail 4 "host-key" "The device at $P_HOST shows another SSH host key than the pinned one, so the login was not sent" \
            "Expected only after the SFTP server app was reinstalled or reset. Confirm that on the phone first; then pin the new key: rigz tool phone -p $NAME --pin" "$extra"
    fi
    if grep -qiE 'connection refused|no route to host|i/o timeout|network is unreachable|connection reset|timed out|connection lost|broken pipe' <<<"$text" \
        || grep -qE '(^|[^A-Za-z])EOF($|[^A-Za-z])' <<<"$text"; then
        fail 4 "unreachable" "The connection to the phone at $P_HOST:$P_PORT failed" "$UNREACHABLE_HINT Then run the same command again." "$extra"
    fi
    if grep -qiE 'directory not found' <<<"$text"; then
        fail 1 "remote-missing" "The folder '$P_REMOTE' was not found on the phone" "Check the folder name and the root folder configured in the SFTP server app." "$extra"
    fi
    if [[ -n "$text" ]]; then
        fail 1 "rclone-failed" "rclone failed: $(sed -n 1p <<<"$text")" "See $LOG_FILE" "$extra"
    fi
    fail 1 "rclone-failed" "rclone failed without an error message" "See $LOG_FILE" "$extra"
}

# After a listing call: stop on a signal, and turn a failure into its exit code.
after_listing() {
    [[ -z "$INTERRUPTED" ]] || interrupted
    [[ "$CHILD_RC" -eq 0 ]] || classify_failure "$LOG_FILE"
}

count_local_files() {
    [[ -d "$P_DEST" ]] || { echo 0; return; }
    find "$P_DEST" -type f 2>/dev/null | wc -l | tr -d ' '
}

# Leftovers of interrupted transfers, into the array PARTIALS: rclone's temporary name is
# <name>.<8 hex digits>.partial. Read with NUL separators, so any file name is safe.
PARTIALS=()
find_partials() {
    local h='[0-9a-f]'
    PARTIALS=()
    [[ -d "$P_DEST" ]] || return 0
    mapfile -d '' PARTIALS < <(find "$P_DEST" -type f -name "*.$h$h$h$h$h$h$h$h.partial" -print0 2>/dev/null || true)
}

# read_sums <log> <dry-run 0|1>: sets SUM_FILES, SUM_BYTES and SUM_DELETES from a run log.
SUM_FILES=0 SUM_BYTES=0 SUM_DELETES=0
read_sums() {
    IFS=$'\t' read -r SUM_FILES SUM_BYTES SUM_DELETES < <(log_sums "$1" "$2") || true
    if [[ ! "$SUM_FILES" =~ ^[0-9]+$ || ! "$SUM_BYTES" =~ ^[0-9]+$ || ! "$SUM_DELETES" =~ ^[0-9]+$ ]]; then
        fail 1 "log-unreadable" "The rclone log could not be read, so the result of the run is not known" "See $LOG_FILE"
    fi
}

# ---------------------------------------------------------------------------
# Modes
# ---------------------------------------------------------------------------

mode_list() {
    local rows=() name host port up
    if [[ "$(jq 'length' <<<"$ALL_PROFILES")" -eq 0 ]]; then
        [[ "$JSON" -eq 1 ]] || echo "  ℹ️   No phone profile yet. Create one with: rigz tool phone --add <name>"
        finish 0 '{"profiles": []}'
    fi
    [[ "$JSON" -eq 1 ]] || echo "==> Phone profiles ($PROFILES_FILE)"
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        host="$(jq -r --arg n "$name" '.[$n].host // ""' <<<"$ALL_PROFILES")"
        port="$(jq -r --arg n "$name" '.[$n].port // 2222' <<<"$ALL_PROFILES")"
        up=false
        if [[ -n "$host" && "$port" =~ ^[0-9]+$ ]] && phone_answers "$host" "$port"; then up=true; fi
        rows+=("$(jq -c --arg n "$name" --argjson reachable "$up" --arg dest "$(phone_normalize_dest "$(jq -r --arg n "$name" '.[$n].dest // ""' <<<"$ALL_PROFILES")")" \
            '.[$n] as $p | {name: $n, host: ($p.host // ""), port: ($p.port // 2222), remote: ($p.remote // ""), dest: $dest,
              reachable: $reachable, hostKeyPinned: (($p.hostKeys // "") != "")}' <<<"$ALL_PROFILES")")
        if [[ "$JSON" -ne 1 ]]; then
            jq -r --arg mark "$([[ "$up" == true ]] && echo '✅' || echo '⚠️ ')" '"  \($mark)  \(.name)  \(.host):\(.port)  \(.remote) -> \(.dest)"' <<<"${rows[-1]}"
        fi
    done < <(jq -r 'keys[]' <<<"$ALL_PROFILES")
    [[ "$JSON" -eq 1 ]] || echo "  (✅ answers on its port now, ⚠️  does not)"
    finish 0 "$(printf '%s\n' "${rows[@]}" | jq -cs '{profiles: .}')"
}

# Reads the host keys the phone offers, as "algo key,algo key" (the format rclone pins).
scan_host_keys() {
    command -v ssh-keyscan &>/dev/null || return 1
    # ssh-keyscan also prints "# host:port SSH-2.0-..." banner lines; only key lines are taken.
    ssh-keyscan -T 5 -p "$2" "$1" 2>/dev/null | awk '$1 !~ /^#/ && $3 ~ /^AAAA/ { print $2 " " $3 }' | LC_ALL=C sort -u | paste -sd, -
}

ask() {
    local prompt="$1" default="${2:-}" answer
    if [[ "$JSON" -eq 1 || ! -t 0 ]]; then
        printf '%s' "$default"
        return 0
    fi
    read -r -p "  $prompt${default:+ [$default]}: " answer </dev/tty || answer=""
    printf '%s' "${answer:-$default}"
}

mode_add() {
    NAME="$ADD_NAME"
    [[ "$NAME" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] \
        || fail 2 "name-invalid" "Profile name '$NAME' must be letters, digits, '-' or '_'"
    local old all same_phone=0
    old="$(jq -c --arg n "$NAME" '.[$n] // {}' <<<"$ALL_PROFILES")"
    if [[ "$old" != "{}" && "$FORCE" -ne 1 ]]; then
        fail 2 "profile-exists" "A profile named '$NAME' already exists" "Replace it with --force, or edit $PROFILES_FILE"
    fi
    [[ "$JSON" -eq 1 ]] || echo "==> New phone profile '$NAME'"
    P_HOST="${A_HOST:-$(ask 'Phone address (IP or host name)')}"
    P_PORT="${A_PORT:-$(ask 'SFTP port' 2222)}"
    P_REMOTE="$(normalize_remote "${A_REMOTE:-$(ask 'Folder on the phone' 'DCIM/Camera')}")"
    P_DEST="$(phone_normalize_dest "${A_DEST:-$(ask "Local folder ($(phone_dest_example))")}")"
    P_OP_USER="${A_OP_USER:-$(ask 'op:// reference of the user name')}"
    P_OP_PASS="${A_OP_PASS:-$(ask 'op:// reference of the password')}"
    P_OP_ACCOUNT="${A_OP_ACCOUNT:-$(ask '1Password account address (empty: find it by vault)')}"
    P_TRANSFERS="${A_TRANSFERS:-2}"
    validate_fields "New profile '$NAME'"
    refuse_shared_dest "$NAME" "$P_DEST"

    # Trust on first use: remember the key the phone shows now, so a later run refuses another
    # device. Replacing a profile of the same phone keeps its pinned key: only --pin changes one.
    P_HOST_KEYS=""
    if [[ "$(jq -r '.host // ""' <<<"$old")" == "$P_HOST" && "$(jq -r '.port // 2222' <<<"$old")" == "$P_PORT" ]]; then
        same_phone=1
        P_HOST_KEYS="$(jq -r '.hostKeys // ""' <<<"$old")"
    fi
    if [[ -z "$P_HOST_KEYS" ]] && phone_answers "$P_HOST" "$P_PORT"; then
        same_phone=0
        P_HOST_KEYS="$(scan_host_keys "$P_HOST" "$P_PORT" || true)"
    fi

    # Keys this command does not ask for (exclude) survive a replacement.
    all="$(jq -c --arg n "$NAME" --arg host "$P_HOST" --argjson port "$P_PORT" --arg remote "$P_REMOTE" --arg dest "$P_DEST" \
        --arg opUser "$P_OP_USER" --arg opPass "$P_OP_PASS" --arg opAccount "$P_OP_ACCOUNT" --argjson transfers "$P_TRANSFERS" --arg hostKeys "$P_HOST_KEYS" \
        '.[$n] = (((.[$n] // {}) | del(.opAccount, .hostKeys))
            + {host: $host, port: $port, remote: $remote, dest: $dest, opUser: $opUser, opPass: $opPass, transfers: $transfers}
            + (if $opAccount != "" then {opAccount: $opAccount} else {} end)
            + (if $hostKeys != "" then {hostKeys: $hostKeys} else {} end))' <<<"$ALL_PROFILES")"
    write_profiles "$all"
    if [[ "$JSON" -ne 1 ]]; then
        echo "  ✅  Saved profile '$NAME' in $PROFILES_FILE (no password is stored)"
        if [[ -z "$P_HOST_KEYS" ]]; then
            echo "  ⚠️  The phone did not answer, so its SSH host key is not pinned yet (run: rigz tool phone -p $NAME --pin)"
        elif [[ "$same_phone" -eq 1 ]]; then
            echo "  ✅  Kept the pinned SSH host key of this phone"
        else
            echo "  ✅  Pinned the phone's SSH host key"
        fi
        echo "  ℹ️   Next: rigz tool phone -p $NAME -c   (check), then: rigz tool phone -p $NAME   (preview)"
    fi
    finish 0 "$(jq -cn --arg file "$PROFILES_FILE" --argjson pinned "$([[ -n "$P_HOST_KEYS" ]] && echo true || echo false)" '{file: $file, hostKeyPinned: $pinned}')"
}

mode_pin() {
    load_profile
    require_phone
    local keys all changed=false
    keys="$(scan_host_keys "$P_HOST" "$P_PORT" || true)"
    [[ -z "$INTERRUPTED" ]] || interrupted
    [[ -n "$keys" ]] || fail 1 "keyscan-failed" "Could not read the phone's SSH host key" "It is read with ssh-keyscan, a part of the OpenSSH client."
    if [[ -n "$P_HOST_KEYS" && "$keys" != "$P_HOST_KEYS" ]]; then changed=true; fi
    all="$(jq -c --arg n "$NAME" --arg k "$keys" '.[$n].hostKeys = $k' <<<"$ALL_PROFILES")"
    write_profiles "$all"
    if [[ "$JSON" -ne 1 ]]; then
        if [[ "$changed" == true ]]; then
            echo "  ⚠️  The phone's SSH host key CHANGED and the new one is now pinned for '$NAME'. Expected after reinstalling the app; otherwise check which device answers at $P_HOST."
        else
            echo "  ✅  Pinned the phone's SSH host key for '$NAME'"
        fi
    fi
    finish 0 "$(jq -cn --argjson changed "$changed" '{hostKeyPinned: true, changed: $changed}')"
}

mode_check() {
    local version size_json count bytes combined="" missing differ broken=0 compared n_partials removed=0 free code=0 extra f active=false
    load_profile
    # A check has its own log: the log of the profile belongs to the transfer that may be
    # running right now, and a check must not write into it.
    LOG_FILE="${LOG_FILE%-rclone.log}-check.log"
    if [[ "$APPLY" -eq 1 ]]; then lock_profile; fi
    [[ "$JSON" -eq 1 ]] || echo "==> Checking phone sync '$NAME' ($P_HOST:$P_PORT $P_REMOTE -> $P_DEST)"
    require_rclone
    version="$("$RCLONE_BIN" version 2>/dev/null | sed -n 1p)"
    say "  ✅  $version"
    check_dest
    if [[ -d "$P_DEST" ]]; then
        say "  ✅  Destination $P_DEST exists and is writable"
    else
        say "  ℹ️   Destination $P_DEST does not exist yet; --apply creates it"
    fi
    if [[ -n "$P_HOST_KEYS" ]]; then
        say "  ✅  The phone's SSH host key is pinned"
    else
        warn_unpinned
    fi
    require_phone
    say "  ✅  The phone answers at $P_HOST:$P_PORT"
    read_login
    say "  → Listing $P_REMOTE on the phone..."
    phone_rclone "$WORK/size.json" "$LOG_FILE" size --json "$(SRC)" "${FILTERS[@]}" "${RCLONE_TUNING[@]}" --use-json-log
    after_listing
    size_json="$(cat "$WORK/size.json")"
    count="$(jq -r '.count // empty' <<<"$size_json" 2>/dev/null || true)"
    bytes="$(jq -r '.bytes // empty' <<<"$size_json" 2>/dev/null || true)"
    if [[ ! "$count" =~ ^[0-9]+$ || ! "$bytes" =~ ^[0-9]+$ ]]; then
        fail 1 "rclone-failed" "rclone did not report the size of $P_REMOTE" "See $LOG_FILE"
    fi
    say "  ✅  Login works; $P_REMOTE holds $count file(s), $(human_bytes "$bytes")"

    # Name and size comparison, phone -> here: "=" same, "+" missing here, "*" another size
    # here, "!" could not be compared. rclone exits 1 for a difference too, so its exit code
    # says nothing: the comparison counts only when every phone file has a line and none is "!".
    # More lines than files are fine: a photo taken since the listing.
    missing="$count"
    differ=0
    if [[ -d "$P_DEST" ]]; then
        say "  → Comparing names and sizes with $P_DEST..."
        phone_rclone "$WORK/combined.txt" "$LOG_FILE" check "$(SRC)" "$P_DEST" --size-only --one-way --combined - "${FILTERS[@]}" "${RCLONE_TUNING[@]}" --use-json-log
        [[ -z "$INTERRUPTED" ]] || interrupted
        combined="$(cat "$WORK/combined.txt")"
        missing="$(grep -c '^+ ' <<<"$combined" || true)"
        differ="$(grep -c '^\* ' <<<"$combined" || true)"
        broken="$(grep -c '^! ' <<<"$combined" || true)"
        compared="$(grep -c '^[=+*] ' <<<"$combined" || true)"
        if [[ "$broken" -gt 0 || "$compared" -lt "$count" ]]; then
            extra="$(jq -cn --argjson files "$count" --argjson compared "$compared" '{phoneFiles: $files, compared: $compared}')"
            if ! phone_answers "$P_HOST" "$P_PORT"; then
                fail 4 "unreachable" "The phone stopped answering during the comparison ($compared of $count file(s) compared)" "$UNREACHABLE_HINT Then run the check again." "$extra"
            fi
            fail 1 "check-incomplete" "The comparison is not complete: $compared of $count file(s) compared, $broken with an error" "Run the check again; see $LOG_FILE" "$extra"
        fi
    fi
    if [[ "$differ" -gt 0 ]]; then
        code=1
        say "  ❌  $differ file(s) here have another size than on the phone (truncated or changed); a copy replaces them:"
        awk '/^\* / && n++ < 10 { sub(/^\* /, "        "); print }' <<<"$combined" | while IFS= read -r line; do say "$line"; done
        if [[ "$differ" -gt 10 ]]; then say "        ... and $((differ - 10)) more"; fi
    else
        say "  ✅  No file here has another size than on the phone"
    fi
    if [[ "$missing" -gt 0 ]]; then
        say "  ℹ️   $missing file(s) on the phone are missing here (preview a copy: rigz tool phone -p $NAME)"
    else
        say "  ✅  Every file of $P_REMOTE is here"
    fi

    find_partials
    n_partials="${#PARTIALS[@]}"
    if [[ "$n_partials" -gt 0 ]]; then
        if [[ "$APPLY" -eq 1 ]]; then
            for f in "${PARTIALS[@]}"; do
                rm -f -- "$f" && removed=$((removed + 1))
            done
            say "  ✅  Removed $removed leftover .partial file(s) of interrupted transfers"
        elif run_active; then
            active=true
            say "  ℹ️   $n_partials .partial file(s) in $P_DEST belong to a transfer that is running now"
        else
            say "  ⚠️  $n_partials leftover .partial file(s) of interrupted transfers in $P_DEST (remove them with: rigz tool phone -p $NAME -c --apply)"
        fi
    fi
    free="$(free_bytes)"
    extra="$(jq -cn --arg rclone "$version" --arg dest "$P_DEST" --argjson files "$count" --argjson bytes "$bytes" --argjson missing "$missing" \
        --argjson differ "$differ" --argjson partials "$n_partials" --argjson removed "$removed" --arg free "$free" \
        --argjson pinned "$([[ -n "$P_HOST_KEYS" ]] && echo true || echo false)" --argjson active "$active" \
        --argjson differing "$(awk '/^\* / && n++ < 100 { sub(/^\* /, ""); print }' <<<"$combined" | jq -Rcs 'split("\n") | map(select(. != ""))')" \
        '{rclone: $rclone, dest: $dest, phoneFiles: $files, phoneBytes: $bytes, missingHere: $missing, sizeDiffers: $differ, differing: $differing,
          partials: $partials, partialsRemoved: $removed, transferRunning: $active, hostKeyPinned: $pinned, freeBytes: (if $free == "" then null else ($free | tonumber) end)}
         + (if $differ > 0 then {error: "size-differs", message: "\($differ) file(s) here have another size than on the phone", hint: "A copy replaces them: rigz tool phone --apply"} else {} end)')"
    finish "$code" "$extra"
}

# run_transfer <rclone verb> <dry-run 0|1> [extra flags...] -> writes $LOG_FILE, sets CHILD_RC
run_transfer() {
    local verb="$1" dry="$2"
    shift 2
    local args=("$verb" "$(SRC)" "$P_DEST" --size-only --transfers "$P_TRANSFERS" "${FILTERS[@]}" "${RCLONE_TUNING[@]}"
        --use-json-log --log-level INFO --log-file "$LOG_FILE" "$@")
    : > "$LOG_FILE"
    if [[ "$dry" -eq 1 ]]; then
        phone_rclone /dev/null /dev/null "${args[@]}" --stats 0 --dry-run
        return 0
    fi
    # Every 30 s rclone adds a line with bytes, speed and ETA to the log, so a run without a
    # terminal can be followed there. On a terminal --progress shows the same live.
    args+=(--stats 30s)
    rm -f "$WORK/phone-lost"
    WATCH=1
    if [[ "$JSON" -ne 1 && -t 1 ]]; then
        phone_rclone /dev/stdout /dev/null "${args[@]}" --progress
    else
        phone_rclone /dev/null /dev/null "${args[@]}"
    fi
    WATCH=0
}

# Sums of a run log: "<files> <bytes> <deletes>" for a preview (skipped ...) or a real run.
log_sums() {
    local log="$1" dry="$2"
    if [[ "$dry" -eq 1 ]]; then
        jq -Rrn '[inputs | fromjson? | objects] as $l
            | [($l | map(select(.skipped == "copy")) | length), ($l | map(select(.skipped == "copy") | (.size // 0)) | add // 0),
               ($l | map(select(.skipped == "delete")) | length)] | @tsv' "$log"
    else
        jq -Rrn '[inputs | fromjson? | objects] as $l
            | [($l | map(select((.msg // "") | startswith("Copied"))) | length),
               ($l | map(select((.msg // "") | startswith("Copied")) | (.size // 0)) | add // 0),
               ($l | map(select(.msg == "Deleted")) | length)] | @tsv' "$log"
    fi
}

# The files rclone logged an error for. An error about the whole folder names an sftp://
# address with the user name in it: that is no file, and it is left out.
failed_objects() {
    jq -Rrn '[inputs | fromjson? | objects | select(.level == "error" and ((.object // "") | type) == "string" and (.object // "") != "") | .object
        | select(startswith("sftp://") | not)] | unique | .[0:200][]' "$1" 2>/dev/null || true
}

# The first ten names a preview would copy or delete, as a JSON array.
preview_sample() {
    jq -Rcn --arg what "$2" '[limit(10; inputs | fromjson? | objects | select(.skipped == $what) | .object)]' "$1" 2>/dev/null || echo '[]'
}

print_sample() {
    local sample="$1" total="$2"
    jq -r '.[] | "        " + .' <<<"$sample" | while IFS= read -r line; do say "$line"; done
    if [[ "$total" -gt 10 ]]; then say "        ... and $((total - 10)) more"; fi
    return 0
}

lines_json() {
    jq -Rcs 'split("\n") | map(select(. != ""))' <<<"$1"
}

mode_transfer() {
    local verb="copy" files=0 bytes=0 deletes=0 local_files free needs_force=false sample del_sample base
    local done_files=0 done_bytes=0 done_deletes=0 failed errors retried="" n_failed n_partials duration result
    [[ "$MODE" == "mirror" ]] && verb="sync"
    if [[ "$MODE" == "mirror" && "$APPLY" -eq 1 && "$ALLOW_DELETE" -ne 1 ]]; then
        fail 2 "allow-delete-needed" "--mirror --apply deletes local files that are no longer on the phone" \
            "Look at the preview first (rigz tool phone -m), then add --allow-delete."
    fi
    load_profile
    require_rclone
    lock_profile
    check_dest
    [[ "$JSON" -eq 1 ]] || echo "==> Phone $MODE '$NAME': $P_HOST:$P_PORT $P_REMOTE -> $P_DEST$([[ "$APPLY" -eq 1 ]] || echo '  (preview)')"
    warn_unpinned
    require_phone
    read_login

    if [[ "$MODE" == "mirror" ]]; then
        # An empty listing is nearly always a wrong folder or a stalled server; mirroring it
        # would delete everything here.
        say "  → Listing $P_REMOTE on the phone..."
        phone_rclone "$WORK/size.json" "$LOG_FILE" size --json "$(SRC)" "${FILTERS[@]}" "${RCLONE_TUNING[@]}" --use-json-log
        after_listing
        if [[ "$(jq -r '.count // 0' "$WORK/size.json")" -eq 0 ]]; then
            fail 1 "phone-empty" "The phone lists no files in '$P_REMOTE', so a mirror would delete every local file" \
                "Check the folder name and the phone; nothing was changed."
        fi
    fi

    # The preview always runs first: it gives the size to check against the free space, the
    # deletions a mirror may make, and the total of the transfer.
    say "  → Comparing $P_REMOTE on the phone with $P_DEST..."
    run_transfer "$verb" 1
    after_listing
    read_sums "$LOG_FILE" 1
    files="$SUM_FILES" bytes="$SUM_BYTES" deletes="$SUM_DELETES"
    sample="$(preview_sample "$LOG_FILE" copy)"
    del_sample="$(preview_sample "$LOG_FILE" delete)"
    local_files="$(count_local_files)"
    free="$(free_bytes)"
    if [[ "$MODE" == "mirror" && "$deletes" -gt 0 ]] && (( deletes * 100 > local_files * MAX_DELETE_PCT )); then
        needs_force=true
    fi
    base="$(jq -cn --arg dest "$P_DEST" --argjson files "$files" --argjson bytes "$bytes" --argjson deletes "$deletes" --arg free "$free" \
        --argjson pinned "$([[ -n "$P_HOST_KEYS" ]] && echo true || echo false)" --argjson needsForce "$needs_force" \
        '{dest: $dest, files: $files, bytes: $bytes, deletes: $deletes, freeBytes: (if $free == "" then null else ($free | tonumber) end),
          hostKeyPinned: $pinned, needsForce: $needsForce}')"

    say "  → To copy: $files file(s), $(human_bytes "$bytes")$([[ -z "$free" ]] || echo " (free here: $(human_bytes "$free"))")"
    print_sample "$sample" "$files"
    if [[ "$MODE" == "mirror" ]]; then
        say "  → To delete here: $deletes file(s) of $local_files"
        print_sample "$del_sample" "$deletes"
    fi
    if [[ -n "$free" ]] && (( bytes > free )); then
        if [[ "$APPLY" -eq 1 ]]; then
            fail 1 "dest-full" "Not enough space: $(human_bytes "$bytes") to copy, $(human_bytes "$free") free at $P_DEST" "Free space or choose another destination; nothing was copied." "$base"
        fi
        say "  ⚠️  Not enough space: $(human_bytes "$bytes") to copy, $(human_bytes "$free") free at $P_DEST"
    fi
    if [[ "$needs_force" == true ]]; then
        if [[ "$APPLY" -eq 1 && "$FORCE" -ne 1 ]]; then
            fail 1 "too-many-deletes" "The mirror would delete $deletes of $local_files local file(s), more than ${MAX_DELETE_PCT}%" \
                "Check the folder on the phone. If that is what you want, add --force." "$base"
        fi
        say "  ⚠️  That is more than ${MAX_DELETE_PCT}% of the local files: --apply also needs --force"
    fi

    if [[ "$APPLY" -ne 1 ]]; then
        duration=$(( $(date +%s) - STARTED ))
        if [[ "$JSON" -ne 1 ]]; then
            if [[ "$files" -eq 0 && "$deletes" -eq 0 ]]; then
                echo "  ✅  Nothing to do: $P_DEST already has every file of $P_REMOTE"
            else
                echo "  ℹ️   Preview only, nothing changed. Run it with: rigz tool phone -p $NAME$([[ "$MODE" == "mirror" ]] && echo ' -m --allow-delete') --apply"
            fi
        fi
        finish 0 "$(jq -c --argjson sample "$sample" --argjson deleteSample "$del_sample" --argjson duration "$duration" \
            '. + {applied: false, sample: $sample, deleteSample: $deleteSample, failed: [], errors: [], durationSec: $duration}' <<<"$base")"
    fi

    if [[ "$files" -eq 0 && "$deletes" -eq 0 ]]; then
        [[ "$JSON" -eq 1 ]] || echo "  ✅  Nothing to do: $P_DEST already has every file of $P_REMOTE"
        finish 0 "$(jq -c --argjson duration "$(( $(date +%s) - STARTED ))" '. + {applied: true, plannedFiles: 0, plannedBytes: 0, failed: [], errors: [], durationSec: $duration}' <<<"$base")"
    fi

    [[ -z "$INTERRUPTED" ]] || interrupted "$base"
    mkdir -p "$P_DEST" || fail 1 "dest-create" "Could not create the destination $P_DEST"
    say "  → Copying $files file(s), $(human_bytes "$bytes"). Live log with speed and ETA every 30 s: $LOG_FILE"
    if [[ "$MODE" == "mirror" ]]; then
        # Never delete more than the preview announced.
        run_transfer "$verb" 0 --max-delete "$deletes"
    else
        run_transfer "$verb" 0
    fi
    read_sums "$LOG_FILE" 0
    done_files="$SUM_FILES" done_bytes="$SUM_BYTES" done_deletes="$SUM_DELETES"
    failed="$(failed_objects "$LOG_FILE")"
    errors="$(log_errors "$LOG_FILE" 5)"
    if [[ "$CHILD_RC" -eq 0 && -z "$INTERRUPTED" ]]; then
        # rclone ended well: a file named in an error was copied by a later attempt.
        retried="$failed"
        failed=""
        errors=""
    fi
    n_failed="$(grep -c . <<<"$failed" || true)"
    find_partials
    n_partials="${#PARTIALS[@]}"
    duration=$(( $(date +%s) - STARTED ))
    result="$(jq -c --argjson files "$done_files" --argjson bytes "$done_bytes" --argjson deletes "$done_deletes" --argjson planned "$files" \
        --argjson plannedBytes "$bytes" --argjson partials "$n_partials" --argjson duration "$duration" \
        --argjson failed "$(lines_json "$failed")" --argjson errors "$(lines_json "$errors")" --argjson retried "$(lines_json "$retried")" \
        '. + {applied: true, files: $files, bytes: $bytes, deletes: $deletes, plannedFiles: $planned, plannedBytes: $plannedBytes,
              failed: $failed, retried: $retried, errors: $errors, partials: $partials, durationSec: $duration}' <<<"$base")"

    say "  → Copied $done_files of $files file(s), $(human_bytes "$done_bytes")$([[ "$MODE" != "mirror" ]] || echo "; deleted $done_deletes here") in ${duration}s"
    if [[ -n "$INTERRUPTED" ]]; then
        fail "$([[ "$INTERRUPTED" == "INT" ]] && echo 130 || echo 143)" "interrupted" "Interrupted; rclone was stopped" \
            "Run the same command again: finished files are skipped." "$result"
    fi
    if [[ "$CHILD_RC" -ne 0 ]]; then
        if [[ -e "$WORK/phone-lost" ]] || ! phone_answers "$P_HOST" "$P_PORT"; then
            fail 4 "unreachable" "The phone stopped answering at $P_HOST:$P_PORT; the transfer was stopped" \
                "$UNREACHABLE_HINT Then run the same command again: finished files are skipped." "$result"
        fi
        if [[ "$done_files" -eq 0 && "$done_deletes" -eq 0 && "$n_failed" -eq 0 ]]; then
            classify_failure "$LOG_FILE" "$result"
        fi
        if grep -qiE 'no space left|disk full|not enough space' <<<"$errors"; then
            fail 1 "dest-full" "The destination $P_DEST is full; $n_failed file(s) were not copied" "Free space, then run the same command again: finished files are skipped." "$result"
        fi
        [[ "$JSON" -eq 1 ]] || awk 'NR <= 20 && $0 != "" { print "        " $0 }' <<<"$failed" >&2
        fail 1 "incomplete" "Not complete: $n_failed file(s) failed${errors:+ ($(sed -n 1p <<<"$errors"))}" \
            "Run the same command again: finished files are skipped. Full log: $LOG_FILE" "$result"
    fi
    if [[ "$JSON" -ne 1 ]]; then
        echo "  ✅  Done: $P_DEST"
        if [[ "$n_partials" -gt 0 ]]; then
            echo "  ⚠️  $n_partials leftover .partial file(s) of interrupted transfers (remove them with: rigz tool phone -p $NAME -c --apply)"
        fi
        echo "  ℹ️   Confirm with: rigz tool phone -p $NAME -c"
    fi
    finish 0 "$result"
}

check_profiles_file
ALL_PROFILES="$(profiles_json)"
case "$MODE" in
    list) mode_list ;;
    add) mode_add ;;
    pin) mode_pin ;;
    check) mode_check ;;
    copy|mirror) mode_transfer ;;
esac
