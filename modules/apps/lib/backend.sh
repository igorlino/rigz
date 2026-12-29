#!/usr/bin/env bash
# modules/apps/lib/backend.sh — the hands of `rigz apps`. rigz reads the app catalog, checks it
# and decides which apps a command works on; this script drives the programs that do the work
# (brew, mas, hdiutil, winget.exe, dpkg) for the apps that rigz names. It is not a command:
# rigz starts it.
#
#   backend.sh status <key>...          the state of each named app, and of every retired app
#   backend.sh install <key>...         APPS_FORCE=true reinstalls, APPS_DRY_RUN=true previews
#   backend.sh uninstall <key>...       APPS_DRY_RUN=true previews
#   backend.sh uninstall-retired        remove the retired apps that are installed
#   backend.sh bundle check|install     Homebrew Bundle against the Brewfile
#   backend.sh bundle left|prune        what left the Brewfile and is still installed: list it,
#                                       or uninstall the formulae (APPS_PRUNE_YES=1 asks nothing)
#   backend.sh hooks <id>:<phase>...    print each pair that has no handler here
#
# rigz passes the catalog as a file of rows (APPS_ROWS): one app on a line, with the unit
# separator between the fields, so nothing here reads JSON. install and uninstall write
# "<key><separator><exit code>" for each app to APPS_RESULTS: 0 done, 3 a person is needed,
# 4 refused because the app is running, anything else failed. rigz makes the summary and the
# exit code of the command from them.
set -euo pipefail
: "${RIGZ_LIB:?rigz starts this script}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# The per-app hooks reach other modules through ROOT.
# shellcheck disable=SC2034
ROOT="$RIGZ_ROOT"
LIB_DIR="$RIGZ_ROOT/modules/apps/lib"

# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/lists.sh
source "$RIGZ_LIB/lists.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

OS="$(platform_os)"
# The libraries below read APPS_DIR and USER_APPS_DIR; ShellCheck does not follow them.
# shellcheck disable=SC2034
if platform_is_macos; then
    APPS_DIR="${APPLICATIONS_DIR:-/Applications}"
else
    APPS_DIR="${APPLICATIONS_DIR:-${WINDOWS_APPS_DIR:-/mnt/c/Program Files}}"
fi
# shellcheck disable=SC2034
USER_APPS_DIR="${USER_APPLICATIONS_DIR:-$HOME/Applications}"
# shellcheck source=lib/lists.sh
source "$RIGZ_LIB/lists.sh"
BREWFILE="${BREWFILE_PATH:-$(rigz_list "$RIGZ_ROOT/modules/apps/data/Brewfile.$OS")}"

# The field separator of the rows and of the results: the unit separator. It is not white space,
# so `read` keeps an empty field.
US=$'\x1f'

# The catalog, by key.
declare -A APP_SOURCE=() APP_PACKAGE=() APP_BUNDLE=() APP_PROCESS=() APP_HOOK=() APP_DEFAULT=() APP_VERSION=()
declare -A RET_SOURCE=() RET_PACKAGE=() RET_BUNDLE=() RET_REPLACED=()
APP_KEYS=()
RETIRED_KEYS=()

# Rows of APPS_ROWS:
#   app     key source package bundle process hook:install hook:uninstall hook:check default version
#   retired key source package bundle replaced_by reason
load_rows() {
    local kind key f2 f3 f4 f5 f6 f7 f8 f9 f10
    # The rest of a retired row, its reason, is for rigz alone and stays in f6.
    while IFS="$US" read -r kind key f2 f3 f4 f5 f6 f7 f8 f9 f10 || [[ -n "$kind" ]]; do
        case "$kind" in
            app)
                APP_KEYS+=("$key")
                APP_SOURCE[$key]="$f2"
                APP_PACKAGE[$key]="$f3"
                APP_BUNDLE[$key]="$f4"
                APP_PROCESS[$key]="$f5"
                APP_HOOK[$key:install]="$f6"
                APP_HOOK[$key:uninstall]="$f7"
                APP_HOOK[$key:check]="$f8"
                # defaults.<system>.sh reads the policy.
                # shellcheck disable=SC2034
                APP_DEFAULT[$key]="$f9"
                APP_VERSION[$key]="$f10"
                ;;
            retired)
                RETIRED_KEYS+=("$key")
                RET_SOURCE[$key]="$f2"
                RET_PACKAGE[$key]="$f3"
                RET_BUNDLE[$key]="$f4"
                RET_REPLACED[$key]="$f5"
                ;;
        esac
    done < "${APPS_ROWS:?rigz passes the catalog}"
}

# Prints one field of app $1 (empty if unset): source, package, bundle, process or version.
app_field() {
    case "$2" in
        source) printf '%s' "${APP_SOURCE[$1]:-}" ;;
        package) printf '%s' "${APP_PACKAGE[$1]:-}" ;;
        bundle) printf '%s' "${APP_BUNDLE[$1]:-}" ;;
        process) printf '%s' "${APP_PROCESS[$1]:-}" ;;
        version) printf '%s' "${APP_VERSION[$1]:-}" ;;
    esac
}

# Prints the hook id app $1 declares for phase $2 (install|uninstall|check); empty if none.
app_hook() {
    printf '%s' "${APP_HOOK[$1:$2]:-}"
}

# shellcheck source=/dev/null
source "$LIB_DIR/data.$OS.sh"
# shellcheck source=/dev/null
source "$LIB_DIR/defaults.$OS.sh"
# shellcheck source=/dev/null
source "$LIB_DIR/hooks.$OS.sh"
# shellcheck source=/dev/null
source "$LIB_DIR/sources.$OS.sh"

# One line for each named app: "app" key path hook-exit-code note handler missing. The path is
# empty when the app is not installed. The note is what the check hook of the app printed, and a
# hook that fails marks the app as not in order. handler is the state of its default-handler
# policy: none, unknown (duti is missing), true or false, with the file types it is not the
# default for. Then one line for each retired app: "retired" key path.
cmd_status() {
    local key path rc note handler miss
    for key in "$@"; do
        path="$(installed_app_path "${APP_BUNDLE[$key]}" "${APP_PACKAGE[$key]}")"
        rc=0 note="" handler="none" miss=""
        if [[ -n "$path" ]]; then
            note="$(run_hook "$key" check "$path" false)" || rc=$?
            note="${note//$'\n'/ }"
            if [[ -n "$(app_default_spec "$key")" ]]; then
                if ! command -v duti &>/dev/null; then
                    handler="unknown"
                else
                    miss="$(app_missing_defaults "$key")"
                    if [[ -z "$miss" ]]; then handler="true"; else handler="false"; fi
                fi
            fi
        fi
        printf 'app%s%s%s%s%s%s%s%s%s%s%s%s\n' "$US" "$key" "$US" "$path" "$US" "$rc" "$US" "$note" "$US" "$handler" "$US" "$miss"
    done
    for key in "${RETIRED_KEYS[@]}"; do
        printf 'retired%s%s%s%s\n' "$US" "$key" "$US" "$(installed_app_path "${RET_BUNDLE[$key]}")"
    done
}

# Records the exit code of the work on one app.
result() {
    printf '%s%s%s\n' "$1" "$US" "$2" >>"${APPS_RESULTS:?rigz passes the place of the results}"
}

cmd_install() {
    local key st
    for key in "$@"; do
        st=0
        install_single_app "$key" "${APP_SOURCE[$key]}" "${APP_PACKAGE[$key]}" "${APP_BUNDLE[$key]}" \
            "${APPS_FORCE:-false}" "${APPS_DRY_RUN:-false}" || st=$?
        result "$key" "$st"
    done
}

cmd_uninstall() {
    local key st
    for key in "$@"; do
        st=0
        uninstall_single_app "$key" "${APP_SOURCE[$key]}" "${APP_PACKAGE[$key]}" "${APP_BUNDLE[$key]}" \
            "${APPS_DRY_RUN:-false}" || st=$?
        result "$key" "$st"
    done
}

# Removes each retired app that is installed, then gives the app that replaces it the default
# handlers again. Stops at the first app that cannot be removed.
cmd_uninstall_retired() {
    local dry_run="${APPS_DRY_RUN:-false}" key replaced_by found=0 repl_set="" st
    for key in "${RETIRED_KEYS[@]}"; do
        [[ -n "$(installed_app_path "${RET_BUNDLE[$key]}")" ]] || continue
        found=$((found + 1))
        st=0
        uninstall_single_app "$key" "${RET_SOURCE[$key]}" "${RET_PACKAGE[$key]}" "${RET_BUNDLE[$key]}" "$dry_run" || st=$?
        result "$key" "$st"
        [[ "$st" -eq 0 ]] || return 0
        replaced_by="${RET_REPLACED[$key]}"
        case " $repl_set " in
            *" $replaced_by "*) ;;
            *)
                repl_set="$repl_set $replaced_by"
                if [[ -n "${APP_BUNDLE[$replaced_by]:-}" && -n "$(installed_app_path "${APP_BUNDLE[$replaced_by]}")" ]]; then
                    configure_app_defaults "$replaced_by" "$dry_run"
                else
                    printf "  ℹ️   %s replaces %s but is not installed — run: rigz apps install -k %s\n" "$replaced_by" "$key" "$replaced_by"
                fi
                ;;
        esac
    done
    [[ "$found" -eq 0 ]] && echo "  ✅  No retired apps installed"
    return 0
}

# left_brewfile sorts what left the Brewfile and is still installed into three lists:
#   LEFT_FORMULAE   formulae that rigz may uninstall after a question
#   LEFT_KEPT       "<formula>: <why it stays>"
#   LEFT_CASKS      casks; a cask is an app, and rigz names it and does not uninstall it here
#
# Homebrew does not record who asked for a formula: one that brew bundle installed and one that
# the person installed with brew install look the same. What it does record is used: a formula
# that came as a dependency, or that another installed formula needs, is not the Brewfile's.
left_brewfile() {
    LEFT_FORMULAE=() LEFT_KEPT=() LEFT_CASKS=()
    local keys formulae casks requested kind name short users
    keys="$(rigz_list_left "$BREWFILE")"
    [[ -n "$keys" ]] || return 0
    formulae="$(brew list --formula -1 2>/dev/null || true)"
    casks="$(brew list --cask -1 2>/dev/null || true)"
    requested="$(brew list --installed-on-request 2>/dev/null | cut -d' ' -f1 || true)"
    local keys_line
    while IFS= read -r keys_line; do
        kind="${keys_line%%:*}"
        name="${keys_line#*:}"
        # A formula of a tap is installed under its last name.
        short="${name##*/}"
        [[ "$short" =~ ^[A-Za-z0-9][A-Za-z0-9@._+-]*$ ]] || continue
        case "$kind" in
            brew)
                grep -qxF "$short" <<<"$formulae" || continue
                if ! grep -qxF "$short" <<<"$requested"; then
                    LEFT_KEPT+=("$short: it came as a dependency of another formula")
                    continue
                fi
                users="$(brew uses --installed "$short" 2>/dev/null | paste -sd' ' - || true)"
                if [[ -n "$users" ]]; then
                    LEFT_KEPT+=("$short: needed by $users")
                    continue
                fi
                LEFT_FORMULAE+=("$short")
                ;;
            cask)
                grep -qxF "$short" <<<"$casks" && LEFT_CASKS+=("$short")
                ;;
        esac
    done <<<"$keys"
    return 0
}

bundle_left() {
    local line
    echo "==> What left $BREWFILE and is still installed..."
    left_brewfile
    if [[ ${#LEFT_FORMULAE[@]} -eq 0 && ${#LEFT_KEPT[@]} -eq 0 && ${#LEFT_CASKS[@]} -eq 0 ]]; then
        echo "  ✅  Nothing: no formula or cask that left the Brewfile is installed"
        return 0
    fi
    for line in ${LEFT_FORMULAE[@]+"${LEFT_FORMULAE[@]}"}; do
        printf "  %-24s formula (remove: rigz apps bundle -x)\n" "$line"
    done
    for line in ${LEFT_KEPT[@]+"${LEFT_KEPT[@]}"}; do
        printf "  %-24s formula, stays: %s\n" "${line%%:*}" "${line#*: }"
    done
    for line in ${LEFT_CASKS[@]+"${LEFT_CASKS[@]}"}; do
        printf "  %-24s cask, an app: rigz does not uninstall it here (yourself: brew uninstall --cask %s)\n" "$line" "$line"
    done
    if [[ ${#LEFT_FORMULAE[@]} -gt 0 ]]; then
        echo "  Homebrew does not record who asked for a formula. One that you also installed yourself looks the"
        echo "  same: keep it by answering no, or name it in the Brewfile of an overlay."
    fi
}

bundle_prune() {
    local name rc=0 still
    bundle_left
    [[ ${#LEFT_FORMULAE[@]} -gt 0 ]] || return 0
    rigz_left_confirm "${APPS_PRUNE_YES:-0}" "Uninstall these ${#LEFT_FORMULAE[@]} formula(e) with Homebrew: ${LEFT_FORMULAE[*]}?" || rc=$?
    if [[ "$rc" -eq 3 ]]; then
        return 3
    elif [[ "$rc" -ne 0 ]]; then
        echo "  Nothing was removed."
        return 0
    fi
    for name in "${LEFT_FORMULAE[@]}"; do
        # No autoremove: only the named formula goes, never what Homebrew thinks is left over.
        HOMEBREW_NO_AUTOREMOVE=1 HOMEBREW_NO_AUTO_UPDATE=1 brew uninstall --formula "$name" || true
        # brew can exit 0 and leave the formula, so look again.
        still="$(brew list --formula -1 2>/dev/null || true)"
        if grep -qxF "$name" <<<"$still"; then
            printf "  ❌  %s is still installed\n" "$name" >&2
            rc=1
        else
            printf "  🗑️   Uninstalled %s\n" "$name"
        fi
    done
    return "$rc"
}

# Homebrew Bundle against the Brewfile. rigz itself prints the path and writes the block of the
# curated apps; this is the part that runs brew.
cmd_bundle() {
    local action="$1"
    platform_is_macos || ensure_brew_in_path || true
    if ! command -v brew &>/dev/null; then
        if platform_is_macos; then
            echo "❌ Error: Homebrew not found. Install Homebrew first: https://brew.sh/" >&2
        else
            echo "❌ Error: Homebrew (Linuxbrew) not found. Run 'rigz tool wsl -b' or install from https://brew.sh/" >&2
        fi
        return 1
    fi
    case "$action" in
        check)
            echo "==> Checking the dependencies of $BREWFILE..."
            local check_rc=0
            brew bundle check --file="$BREWFILE" --verbose || check_rc=$?
            # A note, not a fault: the person decides whether what left the Brewfile goes.
            left_brewfile
            if [[ ${#LEFT_FORMULAE[@]} -gt 0 || ${#LEFT_CASKS[@]} -gt 0 ]]; then
                echo "  ℹ️   Left the Brewfile and still installed: ${LEFT_FORMULAE[*]-} ${LEFT_CASKS[*]-} (see: rigz apps bundle -l)"
            fi
            return "$check_rc"
            ;;
        left) bundle_left ;;
        prune) bundle_prune ;;
        install)
            echo "==> Installing the dependencies of $BREWFILE..."
            if ! platform_is_macos; then
                brew bundle install --file="$BREWFILE"
                return
            fi
            # Without a terminal or an App Store sign-in every mas line fails (see mas_ready in
            # sources.macos.sh), so skip them here and leave them to `rigz apps install -s mas`.
            local key mas_ids="" mas_skip="${HOMEBREW_BUNDLE_MAS_SKIP:-}"
            for key in "${APP_KEYS[@]}"; do
                [[ "${APP_SOURCE[$key]}" == "mas" ]] && mas_ids="${mas_ids:+$mas_ids }${APP_PACKAGE[$key]}"
            done
            if [[ -n "$mas_ids" ]] && ! mas_ready; then
                mas_skip="${mas_skip:+$mas_skip }$mas_ids"
                echo "  ⏭️   Skipping Mac App Store apps (ids: $mas_ids); later, in a terminal: rigz apps install -s mas"
            fi
            # Most curated apps were installed outside Homebrew; adopt them rather than abort on "already an App at"
            HOMEBREW_BUNDLE_MAS_SKIP="$mas_skip" HOMEBREW_CASK_OPTS="--adopt ${HOMEBREW_CASK_OPTS:-}" \
                brew bundle install --file="$BREWFILE"
            ;;
        *)
            echo "backend.sh: bundle takes check, install, left or prune" >&2
            return 2
            ;;
    esac
}

# Prints each "<hook id>:<phase>" that has no handler in hooks.<system>.sh.
cmd_hooks() {
    local pair id phase
    for pair in "$@"; do
        id="${pair%%:*}"
        phase="${pair#*:}"
        declare -F "hook_${id//-/_}_${phase}" >/dev/null || printf '%s\n' "$pair"
    done
}

verb="${1:-}"
shift || true
load_rows
case "$verb" in
    status) cmd_status "$@" ;;
    install) cmd_install "$@" ;;
    uninstall) cmd_uninstall "$@" ;;
    uninstall-retired) cmd_uninstall_retired ;;
    bundle) cmd_bundle "${1:-}" ;;
    hooks) cmd_hooks "$@" ;;
    *)
        echo "backend.sh: rigz starts this script; it is not a command (got: ${verb:-nothing})" >&2
        exit 2
        ;;
esac
