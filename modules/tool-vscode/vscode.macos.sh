#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# modules/tool-vscode/vscode.sh
# Manages Visual Studio Code installation, curated extensions (from modules/tool-vscode/data/vscode-extensions.macos.json),
# extension updates, uncurated extension auditing/removal, catalog validation, and smart security/DX settings.json.
# Uncurated extensions can be allowed temporarily (-t) through ~/.config/rigz/vscode-extra.json; every grant expires.

ROOT="$RIGZ_ROOT"
cd "$ROOT"

# shellcheck source=lib/lists.sh
source "$RIGZ_LIB/lists.sh"
# shellcheck source=modules/tool-vscode/lib/left.sh
source "$RIGZ_ROOT/modules/tool-vscode/lib/left.sh"
VSCODE_EXT_JSON="${VSCODE_EXT_JSON_PATH:-${VSCODE_EXT_DB:-$(rigz_list "$ROOT/modules/tool-vscode/data/vscode-extensions.macos.json")}}"
# The list of rigz itself, without what an overlay changes: the manifest of this module names its
# keys, so the validation compares the two.
VSCODE_EXT_JSON_OWN="${VSCODE_EXT_JSON_PATH:-${VSCODE_EXT_DB:-$ROOT/modules/tool-vscode/data/vscode-extensions.macos.json}}"
VSCODE_EXTRA_JSON="${VSCODE_EXTRA_JSON_PATH:-$HOME/.config/rigz/vscode-extra.json}"
# The entry of this command in the manifest of its module.
COMMANDS_JSON="${COMMANDS_JSON_PATH:-$ROOT/modules/tool-vscode/module.json}"
TEMP_DEFAULT_DAYS=30
TEMP_MAX_DAYS=90
MACOS_APP_CODE="${APPLICATIONS_DIR:-/Applications}/Visual Studio Code.app/Contents/Resources/app/bin/code"
export NODE_NO_WARNINGS=1

show_usage() {
    cat <<'EOF'
Usage: rigz tool vscode [OPTIONS]

Options:
  -c, --check              Verify VS Code CLI, curated extensions, uncurated extensions, and smart settings (default)
  -i, --install            Install Visual Studio Code via Homebrew Cask if missing and link 'code' CLI
  -l, --list               List curated extensions (with install status) and any uncurated installed extensions
  -e, --ext <target>       Install curated extension by short name, extension ID, category (ai|lang|test|devops|git|docs|dx), or 'all'
  -x, --remove <target>    Uninstall extension by short name, extension ID, or 'uncurated' (removes all non-catalog extensions
                           without an active temporary grant); also drops the extension's grant entry
                           'left' removes only the extensions that left the list and are still installed, after a question
  -t, --temp <id>          Temporarily allow and install an uncurated extension ID (repeatable; needs -r)
  -r, --reason <text>      Why the temporary grant is needed (required with -t)
  -d, --days <n>           Temporary grant length in days, 1-90 (default 30; renewing replaces the expiry)
  -y, --yes                Skip the confirmation prompt of -t and of -x left (humans and tests only; agents must never pass it)
  -u, --update             Update all installed VS Code extensions via 'code --update-extensions'
  -s, --settings           Apply smart security, privacy, and DX settings to VS Code settings.json (preserving existing keys)
  -V, --validate           Lint modules/tool-vscode/data/vscode-extensions.macos.json and check it against modules/tool-vscode/module.json
  -h, --help               Show this help message

Temporary grants live in ~/.config/rigz/vscode-extra.json (override: VSCODE_EXTRA_JSON_PATH). Expired grants fail
--check until you remove the extension with -x <id>; nothing is uninstalled automatically.

Without options, runs --check.
EOF
}

require_catalog() {
    local err
    if ! command -v jq &>/dev/null; then
        echo "❌ jq is required to read the VS Code extension catalog (brew install jq)" >&2
        return 1
    fi
    if [[ ! -f "$VSCODE_EXT_JSON" ]]; then
        echo "❌ Error: Extension catalog not found: $VSCODE_EXT_JSON" >&2
        return 1
    fi
    if ! err="$(jq -e 'type == "array" and length > 0' "$VSCODE_EXT_JSON" 2>&1 >/dev/null)"; then
        echo "❌ Error: $VSCODE_EXT_JSON is not a non-empty JSON array${err:+: $err}" >&2
        return 1
    fi
}

# <os>-<arch> of this machine, as used by the catalog's optional "skip_platforms" field (for
# example darwin-arm64, linux-x64). VSCODE_PLATFORM overrides it, mainly for tests.
host_platform() {
    if [[ -n "${VSCODE_PLATFORM:-}" ]]; then
        printf '%s\n' "$VSCODE_PLATFORM"
        return 0
    fi
    local os arch
    os=linux
    platform_is_macos && os=darwin
    arch="$(platform_arch)"
    [[ "$arch" == amd64 ]] && arch=x64
    printf '%s-%s\n' "$os" "$arch"
}

# key, id, category, description, skipped-on-this-platform (true|false)
catalog_rows() {
    jq -r --arg p "$(host_platform)" '
        .[] | [.key, .id, .category, .description, (((.skip_platforms // []) | index($p)) != null)] | @tsv
    ' "$VSCODE_EXT_JSON"
}

# True when the catalog lists skip_platforms for this extension id that include this machine.
is_skipped_here() {
    local target_id
    target_id="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    jq -e --arg t "$target_id" --arg p "$(host_platform)" '
        any(.[]; (.id | ascii_downcase) == $t and (((.skip_platforms // []) | index($p)) != null))
    ' "$VSCODE_EXT_JSON" >/dev/null 2>&1
}

resolve_vscode_settings() {
    if [[ -n "${VSCODE_SETTINGS_PATH:-}" ]]; then
        printf '%s\n' "$VSCODE_SETTINGS_PATH"
        return 0
    fi
    if platform_is_macos; then
        printf '%s\n' "$HOME/Library/Application Support/Code/User/settings.json"
    else
        printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/settings.json"
    fi
}

find_code_bin() {
    if [[ -n "${VSCODE_BIN:-}" && -x "${VSCODE_BIN}" ]]; then
        printf '%s\n' "$VSCODE_BIN"
        return 0
    fi
    if command -v code &>/dev/null; then
        command -v code
        return 0
    fi
    if [[ -x "$MACOS_APP_CODE" ]]; then
        printf '%s\n' "$MACOS_APP_CODE"
        return 0
    fi
    return 1
}

get_installed_extensions() {
    local mode="${1:-ids}"
    local code_bin
    code_bin="$(find_code_bin)" || return 1
    if [[ "$mode" == "versions" ]]; then
        "$code_bin" --list-extensions --show-versions 2>/dev/null | tr '[:upper:]' '[:lower:]' || true
    else
        "$code_bin" --list-extensions 2>/dev/null | tr '[:upper:]' '[:lower:]' || true
    fi
}

# Install one extension and verify the result by listing the installed extensions again: the code
# CLI can fail or skip an install (for example "not available ... for the Mac Silicon platform"),
# so neither its output nor a lack of output proves the extension is there. An optional third
# argument is printed after a failure, such as the command that retries it.
install_extension_verified() {
    local code_bin="$1" ext_id="$2" hint="${3:-}" ext_lower
    ext_lower="$(printf '%s' "$ext_id" | tr '[:upper:]' '[:lower:]')"
    printf "  → Installing %s...\n" "$ext_id"
    "$code_bin" --install-extension "$ext_id" </dev/null || true
    local after
    after="$(get_installed_extensions ids)"
    if grep -qxF "$ext_lower" <<<"$after"; then
        printf "  ✅  Installed %s\n" "$ext_id"
    else
        printf "  ❌  Could not install %s (not installed after the attempt)\n" "$ext_id"
        [[ -z "$hint" ]] || printf "      %s\n" "$hint"
        return 1
    fi
}

is_curated_or_child_id() {
    local target_id
    target_id="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    jq -e --arg t "$target_id" '
        any(.[]; (.id | ascii_downcase) == $t or any(.children[]?; ascii_downcase == $t))
    ' "$VSCODE_EXT_JSON" >/dev/null 2>&1
}

today_utc() {
    date -u +%F
}

# Validates the temporary-grant file (missing file = no grants). Hand edits must keep id + expires.
require_extra() {
    [[ -f "$VSCODE_EXTRA_JSON" ]] || return 0
    local err
    if ! err="$(jq -e '
        def isdate: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$");
        type == "array" and all(.[];
            type == "object"
            and (.id | type == "string" and test("^[a-z0-9-]+\\.[a-z0-9-]+$"))
            and (.expires | isdate)
            and ((has("added") | not) or (.added | isdate)))
    ' "$VSCODE_EXTRA_JSON" 2>&1 >/dev/null)"; then
        echo "❌ Error: $VSCODE_EXTRA_JSON is not a JSON array of {id (lowercase publisher.name), expires YYYY-MM-DD, added?, reason?}${err:+: $err}" >&2
        return 1
    fi
}

extra_json() {
    if [[ -f "$VSCODE_EXTRA_JSON" ]]; then jq -c '.' "$VSCODE_EXTRA_JSON"; else echo '[]'; fi
}

# Newline-separated IDs; state is active (expires today or later) or expired
extra_ids() {
    extra_json | jq -r --arg t "$(today_utc)" --arg s "$1" \
        '.[] | select((.expires >= $t) == ($s == "active")) | .id'
}

extra_ids_json() {
    extra_json | jq -c --arg t "$(today_utc)" --arg s "$1" \
        '[.[] | select((.expires >= $t) == ($s == "active")) | .id]'
}

is_extra_id() {
    local state="$1" id
    id="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
    grep -qxF "$id" <<<"$(extra_ids "$state")"
}

# id, state, days left, days since granted, reason, expires
extra_rows() {
    extra_json | jq -r --arg t "$(today_utc)" '
        def ep: . + "T00:00:00Z" | fromdateiso8601;
        ($t | ep) as $n
        | .[] | [.id, (if .expires >= $t then "active" else "expired" end),
                 (((.expires | ep) - $n) / 86400 | floor),
                 (($n - ((.added // $t) | ep)) / 86400 | floor),
                 (.reason // ""), .expires] | @tsv'
}

print_extra_notes() {
    local id state left age reason _exp
    while IFS=$'\t' read -r id state left age reason _exp; do
        [[ "$state" == "active" ]] || continue
        local note="${left}d left"
        [[ "$left" -eq 0 ]] && note="expires today"
        note="$note, granted ${age}d ago"
        [[ -n "$reason" ]] && note="$note, '$reason'"
        [[ "$age" -ge 90 ]] && note="$note — consider promoting to modules/tool-vscode/data/vscode-extensions.macos.json"
        printf "  ℹ️   Temporary extension allowed: %s (%s)\n" "$id" "$note"
    done < <(extra_rows)
}

# Drops expired IDs from extensions.allowed, except IDs the catalog or an active grant still allows
PRUNE_EXPIRED_JQ='.["extensions.allowed"] |= (if type == "object" then
    with_entries(select(((.key | ascii_downcase) as $k | ($expired - ($keep | keys) | any(. == $k))) | not))
    else . end)'

# Patches only extensions.allowed (catalog + active grants, minus expired grants), keeping every other setting
sync_allowed() {
    local settings_file allowed expired tmp_file
    settings_file="$(resolve_vscode_settings)"
    if [[ ! -s "$settings_file" ]]; then
        configure_vscode_settings
        return
    fi
    if ! jq empty "$settings_file" >/dev/null 2>&1; then
        echo "  ❌  Existing $settings_file is not valid JSON; refusing to overwrite." >&2
        return 1
    fi
    allowed="$(allowed_extensions_json)" || return 1
    expired="$(extra_ids_json expired)"
    tmp_file="${settings_file}.tmp.$$"
    jq --argjson keep "$allowed" --argjson expired "$expired" \
        '.["extensions.allowed"] = ((.["extensions.allowed"] // {}) + $keep) | '"$PRUNE_EXPIRED_JQ" \
        "$settings_file" > "$tmp_file" && mv "$tmp_file" "$settings_file"
}

# Removes grant entries (and their extensions.allowed keys) for the given IDs; curated IDs are never touched
purge_extra_ids() {
    local id ids=()
    for id in "$@"; do
        id="$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')"
        is_curated_or_child_id "$id" && continue
        if extra_json | jq -e --arg i "$id" 'any(.[]; .id == $i)' >/dev/null; then
            ids+=("$id")
        fi
    done
    [[ ${#ids[@]} -gt 0 ]] || return 0

    local drop tmp_file settings_file
    drop="$(printf '%s\n' "${ids[@]}" | jq -R . | jq -sc .)"
    tmp_file="${VSCODE_EXTRA_JSON}.tmp.$$"
    extra_json | jq --argjson drop "$drop" 'map(select(.id as $i | $drop | any(. == $i) | not))' > "$tmp_file" \
        && mv "$tmp_file" "$VSCODE_EXTRA_JSON" || return 1

    settings_file="$(resolve_vscode_settings)"
    if [[ -s "$settings_file" ]] && jq empty "$settings_file" >/dev/null 2>&1; then
        tmp_file="${settings_file}.tmp.$$"
        jq --argjson drop "$drop" '.["extensions.allowed"] |= (if type == "object" then
            with_entries(select((.key | ascii_downcase) as $k | ($drop | any(. == $k)) | not)) else . end)' \
            "$settings_file" > "$tmp_file" && mv "$tmp_file" "$settings_file" || return 1
    fi
    printf "  ✅  Dropped temporary grant(s): %s\n" "${ids[*]}"
}

grant_temp_extensions() {
    local reason="$1" days="$2" assume_yes="$3"
    shift 3
    local ids=() id

    require_catalog || return 1
    require_extra || return 1
    if [[ -z "$reason" ]]; then
        echo "❌ Error: -t requires -r <reason>" >&2
        return 1
    fi
    if [[ "$reason" =~ [[:cntrl:]] ]]; then
        echo "❌ Error: -r reason must be a single line without control characters" >&2
        return 1
    fi
    if [[ ! "$days" =~ ^[0-9]+$ ]] || (( 10#$days < 1 || 10#$days > TEMP_MAX_DAYS )); then
        echo "❌ Error: -d must be an integer from 1 to $TEMP_MAX_DAYS (got '$days')" >&2
        return 1
    fi
    days=$((10#$days))

    for id in "$@"; do
        id="$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')"
        if [[ ! "$id" =~ ^[a-z0-9-]+\.[a-z0-9-]+$ ]]; then
            echo "❌ Error: '$id' is not a publisher.extension ID" >&2
            return 1
        fi
        if is_curated_or_child_id "$id"; then
            echo "❌ Error: $id is already curated; install it with: rigz tool vscode -e $id" >&2
            return 1
        fi
        ids+=("$id")
    done

    local code_bin
    if ! code_bin="$(find_code_bin)"; then
        echo "❌ Error: VS Code 'code' CLI not found. Run 'rigz tool vscode -i' first." >&2
        return 1
    fi

    if [[ "$assume_yes" -ne 1 ]]; then
        if [[ ! -t 0 ]]; then
            echo "❌ Error: -t needs an interactive terminal to confirm (agents: ask the user to run it, do not pass -y)" >&2
            return 3
        fi
        local answer=""
        printf "Allow uncurated extension(s) %s for %d days (reason: %s)? [y/N] " "${ids[*]}" "$days" "$reason"
        read -r answer || true
        if [[ "$answer" != [yY] && "$answer" != [yY][eE][sS] ]]; then
            echo "  ℹ️   Aborted; nothing changed"
            return 1
        fi
    fi

    local today expires tmp_file
    today="$(today_utc)"
    expires="$(jq -nr --argjson d "$days" '(now + $d * 86400) | strftime("%Y-%m-%d")')"
    mkdir -p "$(dirname "$VSCODE_EXTRA_JSON")"
    tmp_file="${VSCODE_EXTRA_JSON}.tmp.$$"
    for id in "${ids[@]}"; do
        # Renewing keeps the original 'added' date so grant age stays visible
        extra_json | jq --arg id "$id" --arg r "$reason" --arg t "$today" --arg e "$expires" '
            (first(.[] | select(.id == $id)) // null) as $old
            | map(select(.id != $id)) + [{id: $id, reason: $r, added: ($old.added // $t), expires: $e}]
        ' > "$tmp_file" && mv "$tmp_file" "$VSCODE_EXTRA_JSON" || return 1
    done
    chmod 600 "$VSCODE_EXTRA_JSON"
    sync_allowed || return 1

    local installed_ids
    installed_ids="$(get_installed_extensions ids)"
    local grant_failed=0
    for id in "${ids[@]}"; do
        printf "  ✅  Allowed %s until %s (%s)\n" "$id" "$expires" "$reason"
        if ! grep -qxF "$id" <<<"$installed_ids"; then
            install_extension_verified "$code_bin" "$id" "The grant is recorded; retry with: rigz tool vscode -t $id -r '$reason'" || grant_failed=1
        fi
    done
    echo "  ℹ️   Reload VS Code (Developer: Reload Window) to apply extensions.allowed"
    [[ "$grant_failed" -eq 0 ]] || return 1
}

resolve_ext_id() {
    local input="$1"
    local found_id
    found_id="$(jq -r --arg k "$input" '
        ($k | ascii_downcase) as $kl
        | first(.[] | select((.key | ascii_downcase) == $kl or (.id | ascii_downcase) == $kl) | .id) // empty
    ' "$VSCODE_EXT_JSON")"
    if [[ -n "$found_id" ]]; then
        printf '%s\n' "$found_id"
        return 0
    fi
    if [[ "$input" == *.* ]]; then
        printf '%s\n' "$input"
        return 0
    fi
    return 1
}

install_vscode() {
    echo "==> Checking Visual Studio Code installation..."
    local code_bin=""
    if code_bin="$(find_code_bin)"; then
        printf "  ✅  VS Code CLI available (%s)\n" "$code_bin"
    elif command -v brew &>/dev/null; then
        echo "  → Installing Visual Studio Code via Homebrew Cask..."
        brew install --cask visual-studio-code
        code_bin="$(find_code_bin || true)"
        if [[ -n "$code_bin" ]]; then
            printf "  ✅  Installed Visual Studio Code (%s)\n" "$code_bin"
        fi
    else
        echo "  ❌  Homebrew not found. Install VS Code manually: https://code.visualstudio.com/" >&2
        return 1
    fi

    link_code_cli
}

# Symlink the app-bundle CLI into ~/.local/bin so `code .` works from any shell
link_code_cli() {
    if ! command -v code &>/dev/null && [[ -x "$MACOS_APP_CODE" ]]; then
        mkdir -p "$HOME/.local/bin"
        ln -sf "$MACOS_APP_CODE" "$HOME/.local/bin/code"
        printf "  ✅  Linked 'code' CLI to %s\n" "$HOME/.local/bin/code"
    fi
}

list_vscode_extensions() {
    require_catalog || return 1
    require_extra || return 1

    local installed_vers=""
    if find_code_bin >/dev/null 2>&1; then
        installed_vers="$(get_installed_extensions versions)"
    fi

    echo "CURATED VSCODE EXTENSIONS"
    echo
    printf "%-18s | %-8s | %-10s | %-40s | %s\n" "NAME" "CATEGORY" "STATUS" "EXTENSION ID" "DESCRIPTION"
    printf -- "-------------------+----------+------------+------------------------------------------+----------------------------------------------------\n"

    while IFS=$'\t' read -r key ext_id category desc skipped; do
        [[ -z "$key" ]] && continue
        local ext_lower status_str="missing"
        ext_lower="$(printf '%s' "$ext_id" | tr '[:upper:]' '[:lower:]')"
        if [[ "$skipped" == "true" ]]; then
            status_str="n/a here"
        elif [[ -n "$installed_vers" ]]; then
            local match
            match="$(printf '%s\n' "$installed_vers" | awk -F'@' -v id="$ext_lower" '$1 == id { print $2; exit 0 }')"
            if [[ -n "$match" ]]; then
                status_str="v${match}"
            fi
        fi
        printf "%-18s | %-8s | %-10s | %-40s | %s\n" "$key" "$category" "$status_str" "$ext_id" "$desc"
    done < <(catalog_rows)

    if [[ -n "$installed_vers" ]]; then
        local uncurated=()
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            local id="${line%%@*}"
            local ver="${line#*@}"
            if ! is_curated_or_child_id "$id" && ! is_extra_id active "$id"; then
                uncurated+=("${id} (v${ver})")
            fi
        done <<< "$installed_vers"

        if [[ ${#uncurated[@]} -gt 0 ]]; then
            echo
            echo "⚠️  UNCURATED INSTALLED EXTENSIONS (review for security/DX overlap):"
            for u in "${uncurated[@]}"; do
                printf "  - %s\n" "$u"
            done
            echo "  Run 'rigz tool vscode -x uncurated' (or '-x <id>') to remove uncurated extensions."
        fi
    fi

    local rows
    rows="$(extra_rows)"
    if [[ -n "$rows" ]]; then
        echo
        echo "TEMPORARY GRANTS ($VSCODE_EXTRA_JSON)"
        local gid gstate gleft gage greason gexp
        while IFS=$'\t' read -r gid gstate gleft gage greason gexp; do
            if [[ "$gstate" == "active" ]]; then
                printf "  - %s  %sd left (until %s, granted %sd ago)  %s\n" "$gid" "$gleft" "$gexp" "$gage" "$greason"
            else
                printf "  - %s  EXPIRED %s  %s — remove with: rigz tool vscode -x %s\n" "$gid" "$gexp" "$greason" "$gid"
            fi
        done <<< "$rows"
    fi
}

install_vscode_extensions() {
    local target="$1"
    require_catalog || return 1

    local code_bin
    if ! code_bin="$(find_code_bin)"; then
        echo "❌ Error: VS Code 'code' CLI not found. Run 'rigz tool vscode -i' first." >&2
        return 1
    fi

    local installed_ids
    installed_ids="$(get_installed_extensions ids)"

    local to_install=()
    if [[ "$target" == "all" ]]; then
        while IFS= read -r ext_id; do
            [[ -n "$ext_id" ]] && to_install+=("$ext_id")
        done < <(jq -r '.[].id' "$VSCODE_EXT_JSON")
    else
        local cat_matches
        cat_matches="$(jq -r --arg c "$target" '
            ($c | ascii_downcase) as $cl
            | .[] | select((.category | ascii_downcase) == $cl) | .id
        ' "$VSCODE_EXT_JSON")"
        if [[ -n "$cat_matches" ]]; then
            while IFS= read -r cid; do
                [[ -n "$cid" ]] && to_install+=("$cid")
            done <<< "$cat_matches"
        else
            local resolved=""
            if ! resolved="$(resolve_ext_id "$target")" || ! is_curated_or_child_id "$resolved"; then
                echo "❌ Error: '$target' is not in the curated VS Code extension catalog ($VSCODE_EXT_JSON)." >&2
                echo "Run 'rigz tool vscode -l' to see curated extension names and categories." >&2
                return 1
            fi
            to_install+=("$resolved")
        fi
    fi

    local ext_id ext_lower install_failed=0
    for ext_id in "${to_install[@]}"; do
        ext_lower="$(printf '%s' "$ext_id" | tr '[:upper:]' '[:lower:]')"
        if is_skipped_here "$ext_id"; then
            printf "  ⚠️   Skipping %s: the catalog lists it as unavailable on %s (skip_platforms)\n" "$ext_id" "$(host_platform)"
        elif grep -qxF "$ext_lower" <<<"$installed_ids"; then
            printf "  ✅  %s is already installed\n" "$ext_id"
        else
            install_extension_verified "$code_bin" "$ext_id" || install_failed=1
        fi
    done
    [[ "$install_failed" -eq 0 ]] || return 1
}

remove_vscode_extensions() {
    local target="$1"
    require_catalog || return 1
    require_extra || return 1

    local code_bin
    if ! code_bin="$(find_code_bin)"; then
        echo "❌ Error: VS Code 'code' CLI not found." >&2
        return 1
    fi

    local installed_ids
    installed_ids="$(get_installed_extensions ids)"

    local to_remove=()
    if [[ "$target" == "uncurated" ]]; then
        while IFS= read -r id; do
            [[ -z "$id" ]] && continue
            if ! is_curated_or_child_id "$id" && ! is_extra_id active "$id"; then
                to_remove+=("$id")
            fi
        done <<< "$installed_ids"

        # Expired grants are uncurated again: drop their entries even when the extension is already gone
        local expired_ids=()
        while IFS= read -r id; do
            [[ -n "$id" ]] && expired_ids+=("$id")
        done < <(extra_ids expired)
        [[ ${#expired_ids[@]} -gt 0 ]] && purge_extra_ids "${expired_ids[@]}"

        if [[ ${#to_remove[@]} -eq 0 ]]; then
            echo "  ✅  No uncurated VS Code extensions installed"
            return 0
        fi
    else
        local resolved=""
        if resolved="$(resolve_ext_id "$target")"; then
            to_remove+=("$resolved")
        else
            echo "❌ Error: Unknown extension '$target' (pass a catalog name, publisher.extension ID, or 'uncurated')." >&2
            return 1
        fi
    fi

    local ext_id ext_lower
    for ext_id in "${to_remove[@]}"; do
        ext_lower="$(printf '%s' "$ext_id" | tr '[:upper:]' '[:lower:]')"
        if grep -qxF "$ext_lower" <<<"$installed_ids"; then
            printf "  → Uninstalling %s...\n" "$ext_id"
            "$code_bin" --uninstall-extension "$ext_id"
            printf "  ✅  Uninstalled %s\n" "$ext_id"
        else
            printf "  ℹ️   %s is not currently installed\n" "$ext_id"
        fi
        [[ "$target" == "uncurated" ]] || purge_extra_ids "$ext_id"
    done
}

update_vscode_extensions() {
    echo "==> Updating VS Code extensions..."
    local code_bin
    if ! code_bin="$(find_code_bin)"; then
        echo "  ℹ️   VS Code 'code' CLI not found, skipping extension update."
        return 0
    fi
    local out rc=0 updated
    out="$("$code_bin" --update-extensions 2>&1)" || rc=$?
    [[ -n "$out" ]] && printf '%s\n' "$out"
    [[ "$rc" -eq 0 ]] || return "$rc"
    updated="$(grep -c "was successfully updated" <<<"$out" || true)"
    if [[ "$updated" -gt 0 ]]; then
        echo "  ✅  Updated $updated VS Code extension(s)"
    else
        echo "  ✅  VS Code extensions are up to date"
    fi
}

allowed_extensions_json() {
    local extras
    extras="$(extra_ids_json active)" || return 1
    jq --argjson extras "$extras" '
        reduce (
            (.[] | if .allow_scope == "extension"
                   then (.id, (.children[]? // empty))
                   else ((.id, (.children[]? // empty)) | split(".")[0])
                   end),
            "github",
            $extras[]
        ) as $k ({}; .[$k] = true)
    ' "$VSCODE_EXT_JSON"
}

smart_settings_json() {
    local allowed
    allowed="$(allowed_extensions_json)"
    jq -n --argjson allowed "$allowed" '{
      "security.workspace.trust.enabled": true,
      "security.workspace.trust.untrustedFiles": "prompt",
      "security.workspace.trust.startupPrompt": "always",
      "security.workspace.trust.banner": "untilTrusted",
      "security.workspace.trust.emptyWindow": true,
      "telemetry.telemetryLevel": "off",
      "redhat.telemetry.enabled": false,
      "gitlens.telemetry.enabled": false,
      "gitlens.plusFeatures.enabled": false,
      "gitlens.showWhatsNewAfterUpgrades": false,
      "extensions.ignoreRecommendations": true,
      "workbench.startupEditor": "none",
      "workbench.editor.enablePreview": false,
      "update.showReleaseNotes": false,
      "git.openRepositoryInParentFolders": "never",
      "files.insertFinalNewline": true,
      "files.trimTrailingWhitespace": true,
      "terminal.integrated.scrollback": 10000,
      "diffEditor.ignoreTrimWhitespace": true,
      "diffEditor.renderSideBySide": true,
      "diffEditor.useInlineViewWhenSpaceIsLimited": false,
      "diffEditor.experimental.showMoves": true,
      "diffEditor.hideUnchangedRegions.enabled": true,
      "files.associations": {
        "justfile": "makefile",
        "*.just": "makefile"
      },
      "extensions.allowed": $allowed
    }'
}

configure_vscode_settings() {
    local settings_file
    settings_file="$(resolve_vscode_settings)"
    echo "==> Configuring VS Code smart settings ($settings_file)..."

    require_catalog || return 1
    require_extra || return 1

    mkdir -p "$(dirname "$settings_file")"
    local smart_json expired
    smart_json="$(smart_settings_json)" || return 1
    expired="$(extra_ids_json expired)"

    if [[ ! -f "$settings_file" || ! -s "$settings_file" ]]; then
        printf '%s\n' "$smart_json" | jq '.' > "$settings_file"
        printf "  ✅  Created %s with smart security & DX defaults\n" "$settings_file"
        return 0
    fi

    if ! jq empty "$settings_file" >/dev/null 2>&1; then
        echo "  ❌  Existing $settings_file is not valid JSON; refusing to overwrite." >&2
        return 1
    fi

    local tmp_file="${settings_file}.tmp.$$"
    trap 'rm -f "$tmp_file"' EXIT

    jq --argjson smart "$smart_json" --argjson expired "$expired" --argjson keep "$(jq -c '.["extensions.allowed"]' <<< "$smart_json")" '
        . as $cur
        | . + $smart
        | .["files.associations"] = (($cur["files.associations"] // {}) + $smart["files.associations"])
        | .["extensions.allowed"] = (($cur["extensions.allowed"] // {}) + $smart["extensions.allowed"])
        | '"$PRUNE_EXPIRED_JQ" "$settings_file" > "$tmp_file"

    mv "$tmp_file" "$settings_file"
    trap - EXIT

    printf "  ✅  Updated %s (preserved existing settings)\n" "$settings_file"
    printf "  ✅  security.workspace.trust.untrustedFiles = prompt\n"
    printf "  ✅  telemetry.telemetryLevel = off (redhat & gitlens telemetry disabled)\n"
    printf "  ✅  extensions.ignoreRecommendations = true & extensions.allowed configured\n"
    printf "  ✅  files.associations configured for justfile / *.just\n"
}

catalog_schema_errors() {
    jq -r '
        def nonempty: type == "string" and length > 0;
        def valid_ext_id: nonempty and test("^[A-Za-z0-9-]+\\.[A-Za-z0-9-]+$");
        def entry_errors($n):
            . as $e
            | (["key", "id", "category", "description"][] as $f
               | select(($e[$f] | nonempty) | not) | "\($n): missing or empty field \($f)"),
              (select(($e.key | nonempty) and (($e.key | test("^[a-z0-9][a-z0-9-]*$")) | not))
               | "\($n): key must match ^[a-z0-9][a-z0-9-]*$"),
              (select(($e.id | nonempty) and (($e.id | valid_ext_id) | not))
               | "\($n): id must match <publisher>.<name> (got \($e.id))"),
              (select(($e.category | nonempty) and ((["ai", "lang", "test", "devops", "git", "docs", "dx"] | index($e.category)) == null))
               | "\($n): unknown category \($e.category) (ai|lang|test|devops|git|docs|dx)"),
              (select(($e | has("children"))
                      and ((($e.children | type) != "array")
                           or ($e.children | length) == 0
                           or (($e.children | all(valid_ext_id)) | not)))
               | "\($n): children must be a non-empty array of <publisher>.<name> extension IDs"),
              (select(($e | has("allow_scope")) and ((["publisher", "extension"] | index($e.allow_scope)) == null))
               | "\($n): allow_scope must be publisher|extension (got \($e.allow_scope))"),
              (select(($e | has("skip_platforms"))
                      and ((($e.skip_platforms | type) != "array")
                           or ($e.skip_platforms | length) == 0
                           or (($e.skip_platforms | all(type == "string" and test("^(darwin|linux)-(arm64|x64)$"))) | not)))
               | "\($n): skip_platforms must be a non-empty array of darwin|linux-arm64|x64 (for example darwin-arm64)");
        if type != "array" or length == 0 then "catalog must be a non-empty array"
        else
            (to_entries[] | .key as $i | .value | entry_errors("entry \($i) (\(.key // "?"))")),
            (group_by(.key) | map(select(length > 1)) | .[] | "duplicate key: \(.[0].key)"),
            (group_by(.id | ascii_downcase) | map(select(length > 1)) | .[] | "duplicate id: \(.[0].id)")
        end
    ' "$VSCODE_EXT_JSON"
}

registry_values() {
    jq -r --arg o "$1" \
        '[.groups.tool.commands.vscode | (.systems.macos // .) | .args[]? | select(.name | startswith($o)) | .values[]?] | sort | join("|")' "$COMMANDS_JSON"
}

validate_vscode_catalog() {
    require_catalog || return 1
    local errors=0 line want_e have_e want_x have_x

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        printf "  ❌  %s\n" "$line" >&2
        errors=$((errors + 1))
    done < <(catalog_schema_errors)

    if [[ "$errors" -eq 0 && -f "$COMMANDS_JSON" ]]; then
        want_e="$(jq -r '[(.[].key), (.[].category), "all"] | unique | sort | join("|")' "$VSCODE_EXT_JSON_OWN")"
        have_e="$(registry_values "-e")"
        if [[ "$have_e" != "$want_e" ]]; then
            printf "  ❌  module.json tool vscode -e values differ from catalog keys/categories\n" >&2
            errors=$((errors + 1))
        fi

        want_x="$(jq -r '[(.[].key), "left", "uncurated"] | unique | sort | join("|")' "$VSCODE_EXT_JSON_OWN")"
        have_x="$(registry_values "-x")"
        if [[ "$have_x" != "$want_x" ]]; then
            printf "  ❌  module.json tool vscode -x values differ from catalog keys\n" >&2
            errors=$((errors + 1))
        fi
    fi

    if [[ "$errors" -gt 0 ]]; then
        printf "❌ %s: %d problem(s)\n" "$VSCODE_EXT_JSON" "$errors" >&2
        return 1
    fi
    printf "✅ %s valid (%d extensions)\n" "$VSCODE_EXT_JSON" "$(jq length "$VSCODE_EXT_JSON")"
}

check_vscode() {
    local ok=1
    echo "==> Checking VS Code installation, extensions & security settings..."

    require_catalog || return 1
    require_extra || return 1

    local code_bin=""
    if code_bin="$(find_code_bin)"; then
        printf "  ✅  VS Code CLI installed (%s)\n" "$code_bin"
    else
        echo "  ❌  VS Code CLI ('code') not found — run: rigz tool vscode -i"
        return 1
    fi
    # The app-bundle fallback keeps rigz working, but `code .` needs the CLI on PATH (VSCODE_BIN is an explicit override)
    if [[ -z "${VSCODE_BIN:-}" ]] && ! command -v code &>/dev/null; then
        echo "  ❌  'code' is not on PATH, so 'code .' fails — run: rigz tool vscode -i"
        ok=0
    fi

    local installed_ids
    installed_ids="$(get_installed_extensions ids)"

    local total_curated=0
    local installed_curated=0
    local missing_curated=() skipped_curated=()

    while IFS=$'\t' read -r key ext_id _cat _desc skipped; do
        [[ -z "$key" ]] && continue
        if [[ "$skipped" == "true" ]]; then
            skipped_curated+=("$key")
            continue
        fi
        total_curated=$((total_curated + 1))
        local ext_lower
        ext_lower="$(printf '%s' "$ext_id" | tr '[:upper:]' '[:lower:]')"
        if grep -qxF "$ext_lower" <<<"$installed_ids"; then
            installed_curated=$((installed_curated + 1))
        else
            missing_curated+=("$key")
        fi
    done < <(catalog_rows)

    if [[ ${#missing_curated[@]} -eq 0 ]]; then
        printf "  ✅  Curated extensions: %d/%d installed\n" "$installed_curated" "$total_curated"
    else
        printf "  ℹ️   Curated extensions: %d/%d installed (missing: %s — run: rigz tool vscode -e all)\n" \
            "$installed_curated" "$total_curated" "${missing_curated[*]}"
    fi
    if [[ ${#skipped_curated[@]} -gt 0 ]]; then
        printf "  ℹ️   Skipped on %s (catalog skip_platforms): %s\n" "$(host_platform)" "${skipped_curated[*]}"
    fi

    local uncurated=()
    while IFS= read -r id; do
        [[ -z "$id" ]] && continue
        if ! is_curated_or_child_id "$id" && ! is_extra_id active "$id"; then
            if is_extra_id expired "$id"; then uncurated+=("$id (expired grant)"); else uncurated+=("$id"); fi
        fi
    done <<< "$installed_ids"

    if [[ ${#uncurated[@]} -eq 0 ]]; then
        printf "  ✅  Zero uncurated third-party extensions installed\n"
    else
        printf "  ❌  Uncurated extension(s) installed: %s — run: rigz tool vscode -x uncurated\n" "${uncurated[*]}"
        mapfile -t left_ids < <(left_extensions)
        if [[ ${#left_ids[@]} -gt 0 ]]; then
            printf "  ℹ️   Of these, %d left the list: %s — remove only these: rigz tool vscode -x left\n" "${#left_ids[@]}" "${left_ids[*]}"
        fi
        ok=0
    fi

    print_extra_notes
    local stale=()
    while IFS= read -r id; do
        [[ -z "$id" ]] && continue
        grep -qxF "$id" <<<"$installed_ids" || stale+=("$id")
    done < <(extra_ids expired)
    if [[ ${#stale[@]} -gt 0 ]]; then
        printf "  ❌  Expired temporary grant(s) still in %s: %s — run: rigz tool vscode -x uncurated\n" "$VSCODE_EXTRA_JSON" "${stale[*]}"
        ok=0
    fi

    local settings_file
    settings_file="$(resolve_vscode_settings)"
    if [[ ! -f "$settings_file" ]]; then
        printf "  ❌  VS Code settings.json not found at %s — run: rigz tool vscode -s\n" "$settings_file"
        return 1
    fi

    local trust_enabled untrusted_files telemetry_level ignore_recs has_allowed
    trust_enabled="$(jq -r 'if .["security.workspace.trust.enabled"] == false then "false" else "true" end' "$settings_file" 2>/dev/null || echo "true")"
    untrusted_files="$(jq -r '.["security.workspace.trust.untrustedFiles"] // "unset"' "$settings_file" 2>/dev/null || echo "unset")"
    telemetry_level="$(jq -r '.["telemetry.telemetryLevel"] // "unset"' "$settings_file" 2>/dev/null || echo "unset")"
    ignore_recs="$(jq -r 'if .["extensions.ignoreRecommendations"] == true then "true" else "false" end' "$settings_file" 2>/dev/null || echo "false")"
    has_allowed="$(jq -r 'if (.["extensions.allowed"] | type) == "object" then "true" else "false" end' "$settings_file" 2>/dev/null || echo "false")"

    if [[ "$trust_enabled" == "true" ]] && [[ "$untrusted_files" == "prompt" || "$untrusted_files" == "newWindow" ]]; then
        printf "  ✅  security.workspace.trust.enabled = true (untrustedFiles = %s)\n" "$untrusted_files"
    else
        printf "  ❌  Workspace Trust posture unsafe (enabled=%s, untrustedFiles=%s) — run: rigz tool vscode -s\n" "$trust_enabled" "$untrusted_files"
        ok=0
    fi

    if [[ "$telemetry_level" == "off" ]]; then
        printf "  ✅  telemetry.telemetryLevel = off\n"
    else
        printf "  ❌  telemetry.telemetryLevel is '%s' (expected 'off') — run: rigz tool vscode -s\n" "$telemetry_level"
        ok=0
    fi

    if [[ "$ignore_recs" == "true" && "$has_allowed" == "true" ]]; then
        printf "  ✅  extensions.allowed & extensions.ignoreRecommendations enabled\n"
    else
        printf "  ❌  extensions.allowed / ignoreRecommendations not configured — run: rigz tool vscode -s\n"
        ok=0
    fi

    [[ "$ok" -eq 1 ]]
}

do_install=0
do_check=0
do_list=0
do_update=0
do_settings=0
do_validate=0
ext_targets=()
remove_targets=()
temp_targets=()
temp_reason=""
temp_days=""
temp_yes=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--install)
            do_install=1
            shift
            ;;
        -c|--check)
            do_check=1
            shift
            ;;
        -l|--list)
            do_list=1
            shift
            ;;
        -u|--update)
            do_update=1
            shift
            ;;
        -s|--settings)
            do_settings=1
            shift
            ;;
        -V|--validate)
            do_validate=1
            shift
            ;;
        -e|--ext)
            if [[ $# -lt 2 || "$2" == -* ]]; then
                echo "❌ Error: $1 requires an extension name, category, or 'all'" >&2
                exit 2
            fi
            ext_targets+=("$2")
            shift 2
            ;;
        -x|--remove)
            if [[ $# -lt 2 || "$2" == -* ]]; then
                echo "❌ Error: $1 requires an extension name, ID, or 'uncurated'" >&2
                exit 2
            fi
            remove_targets+=("$2")
            shift 2
            ;;
        -t|--temp)
            if [[ $# -lt 2 || "$2" == -* ]]; then
                echo "❌ Error: $1 requires a publisher.extension ID" >&2
                exit 2
            fi
            temp_targets+=("$2")
            shift 2
            ;;
        -r|--reason)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "❌ Error: $1 requires a reason" >&2
                exit 2
            fi
            temp_reason="$2"
            shift 2
            ;;
        -d|--days)
            if [[ $# -lt 2 ]]; then
                echo "❌ Error: $1 requires a number of days" >&2
                exit 2
            fi
            temp_days="$2"
            shift 2
            ;;
        -y|--yes)
            temp_yes=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

# -y also answers the question of -x left.
yes_for_left=0
[[ " ${remove_targets[*]-} " == *" left "* ]] && yes_for_left=1
if [[ ${#temp_targets[@]} -eq 0 && ( -n "$temp_reason" || -n "$temp_days" || ( "$temp_yes" -eq 1 && "$yes_for_left" -eq 0 ) ) ]]; then
    echo "❌ Error: -r and -d only apply together with -t <id>, and -y with -t <id> or -x left" >&2
    exit 1
fi

if [[ "$do_install" -eq 0 && "$do_check" -eq 0 && "$do_list" -eq 0 && "$do_update" -eq 0 && "$do_settings" -eq 0 && "$do_validate" -eq 0 && ${#ext_targets[@]} -eq 0 && ${#remove_targets[@]} -eq 0 && ${#temp_targets[@]} -eq 0 ]]; then
    do_check=1
fi

rc=0
ran_step=0

if [[ "$do_validate" -eq 1 ]]; then
    validate_vscode_catalog || rc=1
    ran_step=1
fi

if [[ "$do_install" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    install_vscode || rc=1
    ran_step=1
fi

if [[ ${#remove_targets[@]} -gt 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    for t in "${remove_targets[@]}"; do
        if [[ "$t" == left ]]; then
            left_rc=0
            remove_left_extensions "$temp_yes" || left_rc=$?
            # 3: the question had nobody to answer it, and nothing was removed.
            [[ "$left_rc" -eq 3 ]] && exit 3
            [[ "$left_rc" -eq 0 ]] || rc=1
            continue
        fi
        remove_vscode_extensions "$t" || rc=1
    done
    ran_step=1
fi

if [[ ${#ext_targets[@]} -gt 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    for t in "${ext_targets[@]}"; do
        install_vscode_extensions "$t" || rc=1
    done
    ran_step=1
fi

if [[ ${#temp_targets[@]} -gt 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    grant_temp_extensions "$temp_reason" "${temp_days:-$TEMP_DEFAULT_DAYS}" "$temp_yes" "${temp_targets[@]}" || rc=$?
    ran_step=1
fi

if [[ "$do_settings" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    configure_vscode_settings || rc=1
    ran_step=1
fi

if [[ "$do_update" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    update_vscode_extensions || rc=1
    ran_step=1
fi

if [[ "$do_list" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    list_vscode_extensions || rc=1
    ran_step=1
fi

if [[ "$do_check" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    check_vscode || rc=1
fi

exit "$rc"
