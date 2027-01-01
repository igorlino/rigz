# shellcheck shell=bash
# What a script asks of rigz: the result of a hook, a module that one path needs, and one command
# that runs as root. docs/design.md, "Hook contract", and docs/security.md, "Root", are the contract.
# SOURCE this file; it only defines functions and the variable below.

# Lines for the summary of the run, such as each package that a hook upgraded.
_rigz_hook_details=()

# A message or a note marks each command that a person can run: "declined (run: {{run: rigz apps}})".
# rigz takes the mark off and gives the command its color; without the mark it is plain text. A marked
# command has no "}}" in it: the mark ends there.

# hook_plain <text>: print the text without the marks.
hook_plain() {
    local s="$1" rest
    while [[ "$s" == *'{{run: '*'}}'* ]]; do
        rest="${s#*'{{run: '}"
        s="${s%%'{{run: '*}${rest%%'}}'*}${rest#*'}}'}"
    done
    printf '%s' "$s"
}

# _rigz_color_on: succeeds when what this shell prints reaches a terminal that wants color.
_rigz_color_on() { [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != dumb ]]; }

# _rigz_color_command <command>: set _rigz_colored to the command in the looks that rigz gives it in
# the summary (rigzStyle in cmd/rigz/main.go): green, a flag cyan, a setting before it magenta, a
# <placeholder> yellow and underlined, and an operator plain.
_rigz_color_command() {
    local word look off name sep="" start=1 words
    _rigz_colored=""
    # Words inside quotes are no flags: such a command is green as a whole.
    if [[ "$1" == *[\'\"]* ]]; then
        _rigz_colored=$'\033[32m'"$1"$'\033[39m'
        return 0
    fi
    IFS=' ' read -r -a words <<<"$1"
    for word in ${words[@]+"${words[@]}"}; do
        look=32 off=39 name="$word"
        if [[ "$word" == '&&' || "$word" == '||' || "$word" == '|' || "$word" == ';' ]]; then
            look="" start=1
        elif [[ "$start" -eq 1 && "$word" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            look=35
        else
            start=0
            if [[ "$word" =~ ^--?[A-Za-z] ]]; then look=36 name="${word%%=*}"; fi
            if [[ "$word" == '<'*'>' ]]; then look="4;33" off="24;39"; fi
        fi
        _rigz_colored+="$sep"
        if [[ -z "$look" ]]; then
            _rigz_colored+="$word"
        else
            _rigz_colored+=$'\033['"${look}m$name"$'\033['"${off}m"
            [[ "$name" == "$word" ]] || _rigz_colored+=$'\033[32m'"${word#"$name"}"$'\033[39m'
        fi
        sep=" "
    done
}

# hook_say <text>: print a line for the person who watches, with each marked command in its color on
# a terminal and as plain text elsewhere.
hook_say() {
    local rest="$1" out="" cmd _rigz_colored
    if ! _rigz_color_on; then
        printf '%s\n' "$(hook_plain "$1")"
        return 0
    fi
    while [[ "$rest" == *'{{run: '*'}}'* ]]; do
        out+="${rest%%'{{run: '*}"
        rest="${rest#*'{{run: '}"
        cmd="${rest%%'}}'*}"
        rest="${rest#*'}}'}"
        # A command that ends with a brace: {{run: echo ${X}}}.
        if [[ "$rest" == '}'* ]]; then cmd+='}' rest="${rest#'}'}"; fi
        _rigz_color_command "$cmd"
        out+="$_rigz_colored"
    done
    printf '%s\n' "$out$rest"
}

# hook_note <text>: add one line to the summary of the run.
hook_note() { _rigz_hook_details+=("$1"); }

# _rigz_json_string <text>: print the text as a JSON string.
_rigz_json_string() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\r'/\\r}"
    # JSON allows no other control character in a string.
    s="$(printf '%s' "$s" | LC_ALL=C tr -d '\001-\037')"
    printf '"%s"' "$s"
}

# hook_result <status> <message> [fix]: report what the hook did. The status is one of ok, changed,
# failed, needs-person and needs-restart; the fix is the command that repairs the state. The last
# call wins. What a hook prints is a log: rigz reads the result from this call alone, or from the
# exit code when a hook never makes it (0 ok, 3 needs-person, 5 needs-restart, else failed).
hook_result() {
    local status="$1" message="${2:-}" fix="${3:-}" detail sep=""
    case "$status" in
        ok|changed|failed|needs-person|needs-restart) ;;
        *)
            echo "error: hook_result: unknown status '$status'" >&2
            return 2
            ;;
    esac
    if [[ -z "${RIGZ_RESULT:-}" ]]; then
        # Run by hand, without the engine: say the result.
        printf '%s: %s%s\n' "$status" "$(hook_plain "$message")" "${fix:+ (fix: $fix)}"
        for detail in ${_rigz_hook_details[@]+"${_rigz_hook_details[@]}"}; do
            printf '  - %s\n' "$(hook_plain "$detail")"
        done
        return 0
    fi
    {
        printf '{"schema":1,"status":"%s","message":' "$status"
        _rigz_json_string "$message"
        printf ',"fix":'
        _rigz_json_string "$fix"
        printf ',"details":['
        for detail in ${_rigz_hook_details[@]+"${_rigz_hook_details[@]}"}; do
            printf '%s' "$sep"
            _rigz_json_string "$detail"
            sep=","
        done
        printf ']}\n'
    } >"$RIGZ_RESULT"
}

# hook_exit <status> <message> [fix]: report the result and end the hook with the exit code of
# that status.
hook_exit() {
    hook_result "$@" || exit 2
    case "$1" in
        ok|changed) exit 0 ;;
        needs-person) exit 3 ;;
        needs-restart) exit 5 ;;
        *) exit 1 ;;
    esac
}

# module_enabled <id>: succeeds when the module is enabled. A script that is run by hand, without
# rigz, has no list of modules and takes each one as enabled.
module_enabled() {
    [[ -z "${RIGZ_MODULES+set}" ]] && return 0
    case " $RIGZ_MODULES " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

# require_module <id>: stop with exit 4 when the module is not enabled. For the one path of a
# command that needs a module named in "uses"; the rest of the command works without it.
require_module() {
    module_enabled "$1" && return 0
    echo "error: this needs the module $1, which is not enabled (enable it: rigz module enable $1)" >&2
    exit 4
}

# module_dir <id>: print the folder of an enabled module. A module of an overlay is not below
# RIGZ_ROOT, so a script that reads a file of another module asks here. A script that is run by
# hand, without rigz, gets the folder of the module of rigz itself.
module_dir() {
    local id dir
    if [[ -n "${RIGZ_MODULE_PATHS:-}" ]]; then
        while IFS=$'\t' read -r id dir; do
            if [[ "$id" == "$1" ]]; then
                printf '%s\n' "$dir"
                return 0
            fi
        done <<<"$RIGZ_MODULE_PATHS"
        return 1
    fi
    [[ -d "${RIGZ_ROOT:?}/modules/$1" ]] || return 1
    printf '%s\n' "$RIGZ_ROOT/modules/$1"
}

# extension_files <point>: print the file of every enabled module that claims the extension
# point, one per line (docs/design.md, "Extension points"). A point with one owner prints one
# line at most. Nothing is printed when no module claims the point: the script then does what
# rigz itself does.
extension_files() {
    local point file
    [[ -n "${RIGZ_EXTENSIONS:-}" ]] || return 0
    while IFS=$'\t' read -r point file; do
        [[ "$point" == "$1" && -f "$file" ]] && printf '%s\n' "$file"
    done <<<"$RIGZ_EXTENSIONS"
    return 0
}

# extension_source <point>: source the file of the owner of a point with one owner. Succeeds
# when a module claims the point; the functions of the point are then defined.
extension_source() {
    local file
    file="$(extension_files "$1")"
    file="${file%%$'\n'*}"
    [[ -n "$file" ]] || return 1
    # shellcheck disable=SC1090
    source "$file"
}

# run_elevated <program> [args...]: run one command as root, through rigz. No script calls sudo:
# rigz checks that the module declares needs-sudo, asks for the password once per run and passes
# the arguments as a list, never as a shell string. Exits 3 when nobody can type a password.
run_elevated() {
    "${RIGZ_BIN:?run this command through rigz}" step --elevated -- "$@"
}

# elevation_ready: succeeds when a command can run as root now, without a password prompt. rigz
# asks for the password once, before the first hook of a run; a step that needs root and finds
# none ready is skipped and reported, never left waiting at a prompt.
elevation_ready() {
    [[ -n "${RIGZ_BIN:-}" ]] || return 1
    "$RIGZ_BIN" step --ready
}

# fetch_pinned <id>: download a file that the module pins in data/downloads.json, and print its
# path in the cache of rigz. rigz checks the sha256; a file that does not match is deleted and the
# call fails. A script never downloads a file that it runs or installs in another way.
fetch_pinned() {
    "${RIGZ_BIN:?run this command through rigz}" pkg fetch "$1"
}

# pinned_version <id>: print the version of that download.
pinned_version() {
    "${RIGZ_BIN:?run this command through rigz}" pkg version "$1"
}

# hook_run <ok message> <failed message> <fix> <program> [args...]: run the program and end the
# hook with the result that its exit code names: 0 ok, 3 needs-person, 5 needs-restart, else failed.
hook_run() {
    local good="$1" bad="$2" fix="$3" rc=0
    shift 3
    "$@" || rc=$?
    case "$rc" in
        0) hook_exit ok "$good" ;;
        3) hook_exit needs-person "$bad" "$fix" ;;
        5) hook_exit needs-restart "$bad" "$fix" ;;
        *) hook_exit failed "$bad" "$fix" ;;
    esac
}

# hook_inform <message> <program> [args...]: run a check that only informs, such as the state of
# an optional tool. The result is ok whatever the program finds; a finding adds where to read it.
hook_inform() {
    local message="$1" rc=0
    shift
    "$@" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        hook_exit ok "$message"
    fi
    hook_exit ok "$message, with notes (read them: {{run: rigz doctor -v ${RIGZ_MODULE_ID:-<module>}}})"
}

# _rigz_hook_died <exit code> <command> <exit codes of the pipeline>: report where a hook stopped. bash calls it through the ERR
# trap below, right before "set -e" ends the hook.
_rigz_hook_died() {
    local rc="$1" cmd="$2" line file
    # A failure in $(...) or (...) reaches the hook itself, which can handle it. Without "set -e"
    # nothing ends here.
    [[ "$BASH_SUBSHELL" -eq 0 && "$-" == *e* ]] || return 0
    # These two codes are results by the contract, and a result that the hook reported stays.
    [[ "$rc" -ne 3 && "$rc" -ne 5 && ! -s "$RIGZ_RESULT" ]] || return 0
    read -r line _ file <<<"$(caller 0)"
    file="${file#"$RIGZ_MODULE_DIR/"}"
    file="${file#"${RIGZ_ROOT:-}/"}"
    # The text of the command as the script has it: no variable in it is replaced by its value.
    cmd="${cmd%%$'\n'*}"
    # Of a pipeline bash names one part, and not always the one that failed.
    [[ "$3" != *" "* ]] || cmd="a pipeline on this line"
    [[ "${#cmd}" -le 120 ]] || cmd="${cmd:0:117}..."
    hook_result failed "stopped at $file:$line (exit $rc): $cmd"
}

# Only for the hook itself: a script that a hook starts gets the same variables, and its failure is
# for the hook to judge.
if [[ -n "${RIGZ_RESULT:-}" && -n "${RIGZ_MODULE_DIR:-}" && "${BASH_VERSINFO[0]}" -ge 5 && "$0" == "$RIGZ_MODULE_DIR/hooks/${RIGZ_HOOK:-}.sh" ]]; then
    # errtrace: without it a failure inside a function of the hook does not reach the trap.
    set -o errtrace
    trap '_rigz_hook_died "$?" "$BASH_COMMAND" "${PIPESTATUS[*]}"' ERR
fi
