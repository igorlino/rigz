#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-chrome/chrome.sh
# Unified Google Chrome workstation tool (WSL2 / Windows host & Linux):
#   - Check Chrome app, 1Password extension, and security defaults (--check)
#   - List curated extensions from modules/tool-chrome/data/chrome-extensions.json with live status (--list)
#   - Ensure/install curated or specific Chrome extensions or Chrome app (--install)
#   - Security audit across all Chrome profiles: uncataloged extensions, MV2, high-risk permissions,
#     sideloaded unpacked extensions, and Chrome policies (--audit)
#   - Harden Chrome defaults in favor of 1Password (--harden)
#   - Launch isolated developer Chrome profile with optional localhost CDP port (--dev)
#   - Validate modules/tool-chrome/data/chrome-extensions.json schema and module.json sync (--validate)
#   - Structured JSON output for coding agents (--json)

ROOT="$RIGZ_ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path

# shellcheck source=lib/lists.sh
source "$RIGZ_LIB/lists.sh"
# shellcheck source=modules/tool-chrome/lib/left.sh
source "$RIGZ_ROOT/modules/tool-chrome/lib/left.sh"
EXT_DB="${CHROME_EXT_JSON_PATH:-${CHROME_EXT_JSON:-$(rigz_list "$ROOT/modules/tool-chrome/data/chrome-extensions.json")}}"
# The list of rigz itself, without what an overlay changes: the manifest of this module names its
# keys, so the validation compares the two.
EXT_DB_OWN="${CHROME_EXT_JSON_PATH:-${CHROME_EXT_JSON:-$ROOT/modules/tool-chrome/data/chrome-extensions.json}}"
# The entry of this command in the manifest of its module.
COMMANDS_JSON="${COMMANDS_JSON_PATH:-$ROOT/modules/tool-chrome/module.json}"
CHROME_APP_DIR="${APPLICATIONS_DIR:-${WINDOWS_APPS_DIR:-/mnt/c/Program Files}}"
CHROME_USER_APP_DIR="${USER_APPLICATIONS_DIR:-$HOME/Applications}"
CHROME_DOMAIN="${CHROME_DEFAULTS_DOMAIN:-HKCU\\Software\\Policies\\Google\\Chrome}"
CHROME_LINUX_POLICY_FILE="${CHROME_POLICY_JSON_PATH:-$HOME/.config/google-chrome/policies/managed/rigz-hardening.json}"
# The old tool wrote the same policies to tz-hardening.json; its values move to the new file.
if [[ -z "${CHROME_POLICY_JSON_PATH:-}" && -f "${CHROME_LINUX_POLICY_FILE%/*}/tz-hardening.json" ]]; then
    [[ -f "$CHROME_LINUX_POLICY_FILE" ]] || cp -p "${CHROME_LINUX_POLICY_FILE%/*}/tz-hardening.json" "$CHROME_LINUX_POLICY_FILE"
    rm -f "${CHROME_LINUX_POLICY_FILE%/*}/tz-hardening.json"
fi

resolve_default_chrome_data_dir() {
    if [[ -n "${CHROME_DATA_DIR:-}" ]]; then
        printf '%s\n' "$CHROME_DATA_DIR"
        return 0
    fi
    local win_home
    if platform_is_macos; then
        printf '%s\n' "$HOME/Library/Application Support/Google/Chrome"
    elif win_home="$(resolve_win_home 2>/dev/null)" && [[ -d "$win_home/AppData/Local/Google/Chrome/User Data" ]]; then
        printf '%s\n' "$win_home/AppData/Local/Google/Chrome/User Data"
    else
        printf '%s\n' "$HOME/.config/google-chrome"
    fi
}

CHROME_DATA_DIR="$(resolve_default_chrome_data_dir)"

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RESET=$'\033[0m'
    BOLD=$'\033[1m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
    RED=$'\033[31m'
else
    RESET=""
    BOLD=""
    GREEN=""
    YELLOW=""
    RED=""
fi

show_usage() {
    cat <<'EOF'
Usage: rigz tool chrome [OPTIONS] [<extension>]

Manage Google Chrome extensions, browser security posture, hardening defaults, and isolated dev profiles.

Options:
  -c, --check           Verify Google Chrome app, 1Password integration, and security defaults (default)
  -l, --list            List curated Chrome extensions from modules/tool-chrome/data/chrome-extensions.json with install status
  -i, --install         Ensure target extension (-e <ext> | <ext>), recommended (-a), or Google Chrome is installed
  -e, --extension <ext> Target extension key from modules/tool-chrome/data/chrome-extensions.json or raw 32-char Chrome Extension ID
  -C, --category <cat>  Filter curated extensions by category (security|dev|productivity|a11y)
  -a, --all             With --install, open Web Store for all missing curated extensions
  -A, --audit           Audit all installed extensions across Chrome profiles (uncataloged, MV2, risky permissions, policies)
  -L, --left            List the extensions that left the list and are still installed, with the page of Chrome that removes each
  -H, --harden          Apply Chrome security defaults (disable built-in password/card manager for 1Password, Enhanced Safe Browsing)
  -d, --dev [<url>]     Launch isolated Chrome developer profile (--user-data-dir=~/.cache/rigz/chrome-dev)
  -p, --port <port>     Bind localhost-only CDP remote debugging port (--remote-debugging-port=<port>) with --dev
  -V, --validate        Lint modules/tool-chrome/data/chrome-extensions.json and check it against modules/tool-chrome/module.json
  -n, --dry-run         Preview install, harden, or dev launch actions without opening Chrome or mutating defaults
  -j, --json            Emit structured JSON output for agent and CI workflows
  -h, --help            Show this help message

Examples:
  rigz tool chrome -l                           # List curated extensions with live version and status
  rigz tool chrome -i -e 1password              # Ensure 1Password extension is installed (or open Web Store)
  rigz tool chrome -A -j                        # Run full Chrome extension & policy security audit in JSON
  rigz tool chrome -H                           # Harden Chrome defaults (disable built-in password manager)
  rigz tool chrome -d http://localhost:3000 -p 9222  # Launch isolated dev profile with CDP on 127.0.0.1:9222
EOF
}

require_catalog() {
    local err
    if ! command -v jq &>/dev/null; then
        echo "❌ jq is required to read the Chrome extension catalog (brew install jq)" >&2
        return 1
    fi
    if [[ ! -f "$EXT_DB" ]]; then
        echo "❌ Error: Extension catalog not found: $EXT_DB" >&2
        return 1
    fi
    if ! err="$(jq -e 'type == "array" and length > 0' "$EXT_DB" 2>&1 >/dev/null)"; then
        echo "❌ Error: $EXT_DB is not a non-empty JSON array${err:+: $err}" >&2
        return 1
    fi
}

catalog_schema_errors() {
    jq -r '
        def nonempty: type == "string" and length > 0;
        def valid_ext_id: nonempty and test("^[a-p]{32}$");
        def entry_errors($n):
            . as $e
            | (["key", "id", "category", "description"][] as $f
               | select(($e[$f] | nonempty) | not) | "\($n): missing or empty field \($f)"),
              (select(($e.key | nonempty) and (($e.key | test("^[a-z0-9][a-z0-9-]*$")) | not))
               | "\($n): key must match ^[a-z0-9][a-z0-9-]*$"),
              (select(($e.id | nonempty) and (($e.id | valid_ext_id) | not))
               | "\($n): id must be a 32-char lowercase a-p Chrome extension ID (got \($e.id))"),
              (select(($e.category | nonempty) and ((["security", "dev", "productivity", "a11y"] | index($e.category)) == null))
               | "\($n): unknown category \($e.category) (security|dev|productivity|a11y)"),
              (select(($e | has("recommended")) and (($e.recommended | type) != "boolean"))
               | "\($n): recommended must be a boolean");
        if type != "array" or length == 0 then "catalog must be a non-empty array"
        else
            (to_entries[] | .key as $i | .value | entry_errors("entry \($i) (\(.key // "?"))")),
            (group_by(.key) | map(select(length > 1)) | .[] | "duplicate key: \(.[0].key)"),
            (group_by(.id) | map(select(length > 1)) | .[] | "duplicate id: \(.[0].id)")
        end
    ' "$EXT_DB"
}

registry_values() {
    jq -r --arg o "$1" \
        '[.groups.tool.commands.chrome.args[]? | select(.name | startswith($o)) | .values[]?] | sort | join("|")' "$COMMANDS_JSON"
}

cmd_validate() {
    require_catalog || return 1
    local errors=0 line want_n have_n want_c have_c

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        printf "  ❌  %s\n" "$line" >&2
        errors=$((errors + 1))
    done < <(catalog_schema_errors)

    if [[ "$errors" -eq 0 && -f "$COMMANDS_JSON" ]]; then
        want_n="$(jq -r '[.[].key] | unique | sort | join("|")' "$EXT_DB_OWN")"
        have_n="$(registry_values "-e")"
        if [[ "$have_n" != "$want_n" ]]; then
            printf "  ❌  module.json tool chrome -e values differ from catalog keys (have=%s want=%s)\n" "$have_n" "$want_n" >&2
            errors=$((errors + 1))
        fi

        want_c="$(jq -r '["security", "dev", "productivity", "a11y"] | sort | join("|")' <<< '[]')"
        have_c="$(registry_values "-C")"
        if [[ "$have_c" != "$want_c" ]]; then
            printf "  ❌  module.json tool chrome -C values differ from allowed categories (have=%s want=%s)\n" "$have_c" "$want_c" >&2
            errors=$((errors + 1))
        fi
    fi

    if [[ "$errors" -gt 0 ]]; then
        printf "❌ %s: %d problem(s)\n" "$EXT_DB" "$errors" >&2
        return 1
    fi
    printf "✅ %s valid (%d extensions)\n" "$EXT_DB" "$(jq length "$EXT_DB")"
}

find_chrome_app() {
    local win_home=""
    win_home="$(resolve_win_home 2>/dev/null || true)"
    local candidates=(
        "$CHROME_APP_DIR/Google Chrome.app"
        "$CHROME_USER_APP_DIR/Google Chrome.app"
        "$CHROME_APP_DIR/Google/Chrome/Application/chrome.exe"
        "$CHROME_APP_DIR/chrome.exe"
        "/mnt/c/Program Files/Google/Chrome/Application/chrome.exe"
        "/mnt/c/Program Files (x86)/Google/Chrome/Application/chrome.exe"
    )
    if [[ -n "$win_home" ]]; then
        candidates+=("$win_home/AppData/Local/Google/Chrome/Application/chrome.exe")
    fi
    local c
    for c in "${candidates[@]}"; do
        if [[ -d "$c" || -f "$c" ]]; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    local bin
    for bin in google-chrome google-chrome-stable chromium chromium-browser; do
        if command -v "$bin" &>/dev/null; then
            command -v "$bin"
            return 0
        fi
    done
    return 1
}

get_chrome_version() {
    local app_path
    if ! app_path="$(find_chrome_app)"; then
        printf '%s\n' ""
        return 1
    fi
    local plist="$app_path/Contents/Info.plist"
    if [[ -f "$plist" ]] && command -v defaults &>/dev/null; then
        defaults read "$plist" CFBundleShortVersionString 2>/dev/null || printf '%s\n' "installed"
    elif [[ "$app_path" == *.exe ]]; then
        local ver_dir
        ver_dir="$(find "$(dirname "$app_path")" -maxdepth 1 -type d -regex '.*/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' 2>/dev/null | sort -V | tail -n1 || true)"
        if [[ -n "$ver_dir" ]]; then
            basename "$ver_dir"
        else
            printf '%s\n' "installed"
        fi
    elif [[ -x "$app_path" ]]; then
        "$app_path" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n1 || printf '%s\n' "installed"
    else
        printf '%s\n' "installed"
    fi
}

# Find installed extension directory across profiles; prints "<profile>\t<version>\t<manifest_path>"
find_installed_ext() {
    local ext_id="$1"
    [[ -d "$CHROME_DATA_DIR" ]] || return 1

    local manifest
    while IFS= read -r manifest; do
        [[ -f "$manifest" ]] || continue
        local ver_dir ext_dir prof_dir profile ver
        ver_dir="$(dirname "$manifest")"
        ext_dir="$(dirname "$ver_dir")"
        prof_dir="$(dirname "$(dirname "$ext_dir")")"
        profile="$(basename "$prof_dir")"
        ver="$(basename "$ver_dir")"
        ver="${ver%%_*}"
        printf '%s\t%s\t%s\n' "$profile" "$ver" "$manifest"
        return 0
    done < <(find "$CHROME_DATA_DIR" -maxdepth 5 -type f -path "*/Extensions/${ext_id}/*/manifest.json" 2>/dev/null | sort -r)

    return 1
}

read_chrome_default() {
    local key="$1" fallback="${2:-unset}"
    if [[ -n "${CHROME_DEFAULTS_MOCK_DIR:-}" ]]; then
        if [[ -f "$CHROME_DEFAULTS_MOCK_DIR/$key" ]]; then
            cat "$CHROME_DEFAULTS_MOCK_DIR/$key"
        else
            printf '%s\n' "$fallback"
        fi
        return 0
    fi
    if [[ -f "$CHROME_LINUX_POLICY_FILE" ]]; then
        local val
        val="$(jq -r --arg k "$key" 'if has($k) then (.[$k] | if type == "boolean" then (if . then "1" else "0" end) else tostring end) else empty end' "$CHROME_LINUX_POLICY_FILE" 2>/dev/null || true)"
        if [[ -n "$val" ]]; then
            printf '%s\n' "$val"
            return 0
        fi
    fi
    if command -v reg.exe &>/dev/null; then
        local reg_out
        reg_out="$(reg.exe query "$CHROME_DOMAIN" /v "$key" 2>/dev/null | tr -d '\r' | awk -v k="$key" '$1 == k {print $NF; exit}' || true)"
        if [[ -n "$reg_out" ]]; then
            if [[ "$reg_out" =~ ^0x[0-9a-fA-F]+$ ]]; then
                printf '%d\n' "$((reg_out))"
            else
                printf '%s\n' "$reg_out"
            fi
            return 0
        fi
    fi
    if command -v defaults &>/dev/null; then
        defaults read com.google.Chrome "$key" 2>/dev/null && return 0
    fi
    printf '%s\n' "$fallback"
}

write_chrome_default() {
    local key="$1" type="$2" val="$3"
    if [[ -n "${CHROME_DEFAULTS_MOCK_DIR:-}" ]]; then
        mkdir -p "$CHROME_DEFAULTS_MOCK_DIR"
        if [[ "$type" == "-bool" ]]; then
            [[ "$val" == "true" ]] && printf '1\n' > "$CHROME_DEFAULTS_MOCK_DIR/$key" || printf '0\n' > "$CHROME_DEFAULTS_MOCK_DIR/$key"
        else
            printf '%s\n' "$val" > "$CHROME_DEFAULTS_MOCK_DIR/$key"
        fi
        return 0
    fi
    mkdir -p "$(dirname "$CHROME_LINUX_POLICY_FILE")"
    local existing="{}"
    [[ -f "$CHROME_LINUX_POLICY_FILE" ]] && existing="$(cat "$CHROME_LINUX_POLICY_FILE" 2>/dev/null || echo "{}")"
    case "$type" in
        -bool)
            jq --arg k "$key" --argjson v "$val" '.[$k] = $v' <<< "$existing" > "${CHROME_LINUX_POLICY_FILE}.tmp"
            ;;
        -int)
            jq --arg k "$key" --argjson v "$val" '.[$k] = $v' <<< "$existing" > "${CHROME_LINUX_POLICY_FILE}.tmp"
            ;;
        *)
            jq --arg k "$key" --arg v "$val" '.[$k] = $v' <<< "$existing" > "${CHROME_LINUX_POLICY_FILE}.tmp"
            ;;
    esac
    mv "${CHROME_LINUX_POLICY_FILE}.tmp" "$CHROME_LINUX_POLICY_FILE"

    if command -v reg.exe &>/dev/null; then
        local reg_type="REG_SZ" reg_val="$val"
        if [[ "$type" == "-bool" ]]; then
            reg_type="REG_DWORD"
            [[ "$val" == "true" ]] && reg_val="1" || reg_val="0"
        elif [[ "$type" == "-int" ]]; then
            reg_type="REG_DWORD"
        fi
        reg.exe add "$CHROME_DOMAIN" /v "$key" /t "$reg_type" /d "$reg_val" /f >/dev/null 2>&1 || true
    elif command -v defaults &>/dev/null; then
        defaults write com.google.Chrome "$key" "$type" "$val" 2>/dev/null || true
    fi
}

validate_category() {
    local cat="$1"
    case "$cat" in
        security|dev|productivity|a11y) return 0 ;;
        *)
            echo "❌ Unknown category '$cat' (expected: security|dev|productivity|a11y)" >&2
            exit 1
            ;;
    esac
}

resolve_ext_id_and_key() {
    local input="$1"
    require_catalog || exit 1
    if [[ "$input" =~ ^[a-p]{32}$ ]]; then
        local mapped_key
        mapped_key="$(jq -r --arg id "$input" '.[] | select(.id == $id) | .key' "$EXT_DB" | head -n1)"
        printf '%s\t%s\n' "${mapped_key:-custom}" "$input"
        return 0
    fi
    local found_id
    found_id="$(jq -r --arg k "$input" '.[] | select(.key == $k) | .id' "$EXT_DB" | head -n1)"
    if [[ -z "$found_id" || "$found_id" == "null" ]]; then
        echo "❌ Extension '$input' not found in $EXT_DB." >&2
        echo "Run 'rigz tool chrome -l' to list available curated extensions." >&2
        exit 1
    fi
    printf '%s\t%s\n' "$input" "$found_id"
}

cmd_list() {
    local cat_filter="$1" name_filter="$2" json_out="$3"
    [[ -n "$cat_filter" ]] && validate_category "$cat_filter"
    require_catalog || exit 1

    local rows_json="[]"
    local matched=0

    while IFS=$'\t' read -r key id cat rec desc; do
        [[ -z "$key" ]] && continue
        [[ -n "$cat_filter" && "$cat" != "$cat_filter" ]] && continue
        [[ -n "$name_filter" && "$key" != "$name_filter" && "$id" != "$name_filter" ]] && continue
        matched=$((matched + 1))

        local installed="false" profile="" version=""
        local info
        if info="$(find_installed_ext "$id")"; then
            installed="true"
            IFS=$'\t' read -r profile version _ <<< "$info"
        fi

        if [[ "$json_out" == "true" ]]; then
            rows_json="$(jq -nc \
                --argjson arr "$rows_json" \
                --arg key "$key" \
                --arg id "$id" \
                --arg category "$cat" \
                --argjson recommended "$rec" \
                --argjson installed "$installed" \
                --arg version "$version" \
                --arg profile "$profile" \
                --arg description "$desc" \
                '$arr + [{key:$key, id:$id, category:$category, recommended:$recommended, installed:$installed, version:$version, profile:$profile, description:$description}]')"
        else
            if [[ "$matched" -eq 1 ]]; then
                printf "%s%-16s | %-12s | %-18s | %s%s\n" "$BOLD" "NAME" "CATEGORY" "STATUS" "DESCRIPTION" "$RESET"
                printf -- "-----------------+--------------+--------------------+--------------------------------------------------------\n"
            fi
            local status_raw status_col
            if [[ "$installed" == "true" ]]; then
                status_raw="$(printf "%-18s" "installed v${version}")"
                status_col="${GREEN}${status_raw}${RESET}"
            else
                status_raw="$(printf "%-18s" "missing")"
                status_col="${YELLOW}${status_raw}${RESET}"
            fi
            printf "%-16s | %-12s | %s | %s\n" "$key" "$cat" "$status_col" "$desc"
        fi
    done < <(jq -r '.[] | "\(.key)\t\(.id)\t\(.category)\t\(.recommended // false)\t\(.description)"' "$EXT_DB")

    if [[ "$matched" -eq 0 ]]; then
        echo "❌ No matching Chrome extensions found." >&2
        exit 1
    fi

    if [[ "$json_out" == "true" ]]; then
        jq -n --argjson extensions "$rows_json" '{extensions: $extensions}'
    fi
}

cmd_check() {
    local json_out="$1"
    local ok=true
    local checks_json="[]"
    require_catalog || return 1

    add_check() {
        local name="$1" status="$2" detail="$3" fix="${4:-}"
        if [[ "$json_out" == "true" ]]; then
            checks_json="$(jq -nc \
                --argjson arr "$checks_json" \
                --arg name "$name" \
                --arg status "$status" \
                --arg detail "$detail" \
                --arg fix "$fix" \
                '$arr + [{name:$name, status:$status, detail:$detail} + (if $fix != "" then {fix:$fix} else {} end)]')"
        fi
    }

    [[ "$json_out" != "true" ]] && echo "==> Checking Google Chrome & browser security integration..."

    local app_path chrome_ver=""
    if app_path="$(find_chrome_app)"; then
        chrome_ver="$(get_chrome_version)"
        [[ "$json_out" != "true" ]] && printf "  %s✅  %-32s %s (%s)%s\n" "$GREEN" "Google Chrome" "v${chrome_ver}" "$app_path" "$RESET"
        add_check "chrome-app" "pass" "v${chrome_ver} ($app_path)"
    else
        [[ "$json_out" != "true" ]] && printf "  %s⚠️   %-32s not installed (run: rigz tool chrome -i)%s\n" "$YELLOW" "Google Chrome" "$RESET"
        add_check "chrome-app" "warn" "Google Chrome not found" "rigz tool chrome -i"
        ok=false
    fi

    # Check 1Password browser extension
    local op_ext_id="aeblfdkhhhdcdjpifhhbdiojplfjncoa"
    local op_info
    if op_info="$(find_installed_ext "$op_ext_id")"; then
        local op_prof op_ver
        IFS=$'\t' read -r op_prof op_ver _ <<< "$op_info"
        [[ "$json_out" != "true" ]] && printf "  %s✅  %-32s installed (v%s in %s)%s\n" "$GREEN" "1Password extension" "$op_ver" "$op_prof" "$RESET"
        add_check "1password-extension" "pass" "v${op_ver} (${op_prof})"
    else
        [[ "$json_out" != "true" ]] && printf "  %s⚠️   %-32s missing (run: rigz tool chrome -i -e 1password)%s\n" "$YELLOW" "1Password extension" "$RESET"
        add_check "1password-extension" "warn" "missing" "rigz tool chrome -i -e 1password"
    fi

    # Check curated extensions summary
    local total_curated=0 installed_curated=0
    while IFS=$'\t' read -r _key id; do
        [[ -z "$id" ]] && continue
        total_curated=$((total_curated + 1))
        if find_installed_ext "$id" >/dev/null; then
            installed_curated=$((installed_curated + 1))
        fi
    done < <(jq -r '.[] | "\(.key)\t\(.id)"' "$EXT_DB")
    [[ "$json_out" != "true" ]] && printf "  ℹ️   %-32s %d/%d installed (run: rigz tool chrome -l)\n" "Curated extensions catalog" "$installed_curated" "$total_curated"
    add_check "curated-catalog" "pass" "${installed_curated}/${total_curated} installed"

    # A note, not a fault: Chrome removes an extension, and the person decides.
    local left_keys
    left_keys="$(left_extensions | cut -f1 | paste -sd' ' -)"
    if [[ -n "$left_keys" ]]; then
        [[ "$json_out" != "true" ]] && printf "  ℹ️   %-32s %s (see: rigz tool chrome -L)\n" "Left the list, still installed" "$left_keys"
        add_check "left-the-list" "info" "$left_keys" "rigz tool chrome -L"
    fi

    # Check Chrome password manager policy (should be disabled when using 1Password)
    local pm_enabled
    pm_enabled="$(read_chrome_default PasswordManagerEnabled unset)"
    if [[ "$pm_enabled" == "0" || "$pm_enabled" == "false" ]]; then
        [[ "$json_out" != "true" ]] && printf "  %s✅  %-32s disabled (delegated to 1Password)%s\n" "$GREEN" "Built-in Password Manager" "$RESET"
        add_check "policy:PasswordManagerEnabled" "pass" "disabled (0)"
    else
        [[ "$json_out" != "true" ]] && printf "  %sℹ️   %-32s %s (recommended: disable via 'rigz tool chrome -H')%s\n" "$YELLOW" "Built-in Password Manager" "$pm_enabled" "$RESET"
        add_check "policy:PasswordManagerEnabled" "info" "$pm_enabled" "rigz tool chrome -H"
    fi

    if [[ "$json_out" == "true" ]]; then
        jq -n \
            --argjson ok "$ok" \
            --arg version "$chrome_ver" \
            --argjson checks "$checks_json" \
            '{ok: $ok, chrome_version: $version, checks: $checks}'
    fi

    $ok
}

install_single_ext() {
    local key="$1" ext_id="$2" dry_run="$3"
    local info
    if info="$(find_installed_ext "$ext_id")"; then
        local prof ver
        IFS=$'\t' read -r prof ver _ <<< "$info"
        printf "  %s✅  %-18s (%s) already installed (v%s in %s)%s\n" "$GREEN" "$key" "$ext_id" "$ver" "$prof" "$RESET"
        return 0
    fi

    local url="https://chromewebstore.google.com/detail/$ext_id"
    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] open_url %s  # %s\n" "$url" "$key"
        return 0
    fi

    printf "  → Opening Chrome Web Store for %s (%s): %s\n" "$key" "$ext_id" "$url"
    open_url "$url"
}

cmd_install() {
    local name_filter="$1" cat_filter="$2" install_all="$3" dry_run="$4"
    require_catalog || exit 1

    if [[ -n "$name_filter" ]]; then
        local resolved key ext_id
        resolved="$(resolve_ext_id_and_key "$name_filter")"
        IFS=$'\t' read -r key ext_id <<< "$resolved"
        install_single_ext "$key" "$ext_id" "$dry_run"
        return 0
    fi

    if [[ "$install_all" == "true" || -n "$cat_filter" ]]; then
        [[ -n "$cat_filter" ]] && validate_category "$cat_filter"
        echo "==> Ensuring curated Google Chrome extensions..."
        while IFS=$'\t' read -r key id cat; do
            [[ -z "$key" ]] && continue
            [[ -n "$cat_filter" && "$cat" != "$cat_filter" ]] && continue
            install_single_ext "$key" "$id" "$dry_run"
        done < <(jq -r '.[] | "\(.key)\t\(.id)\t\(.category)"' "$EXT_DB")
        return 0
    fi

    echo "==> Ensuring Google Chrome & recommended extensions..."
    if app_path="$(find_chrome_app)"; then
        printf "  %s✅  Google Chrome already installed (%s)%s\n" "$GREEN" "$app_path" "$RESET"
    elif [[ "$dry_run" == "true" ]]; then
        echo "  [dry-run] winget.exe install --exact --id Google.Chrome"
    elif command -v winget.exe &>/dev/null; then
        echo "  → Installing Google Chrome on Windows host via winget.exe..."
        winget.exe install --exact --id Google.Chrome --accept-source-agreements --accept-package-agreements </dev/null
    elif command -v brew &>/dev/null && platform_is_macos; then
        echo "  → Installing Google Chrome via Homebrew Cask..."
        brew install --cask google-chrome
    else
        echo "  ❌  Google Chrome not found and winget.exe is unavailable." >&2
        return 1
    fi

    while IFS=$'\t' read -r key id; do
        [[ -z "$key" ]] && continue
        install_single_ext "$key" "$id" "$dry_run"
    done < <(jq -r '.[] | select(.recommended == true) | "\(.key)\t\(.id)"' "$EXT_DB")
}

cmd_harden() {
    local dry_run="$1" json_out="$2"
    [[ "$json_out" != "true" ]] && echo "==> Applying Google Chrome security & privacy defaults ($CHROME_DOMAIN)..."

    local settings=(
        "PasswordManagerEnabled|-bool|false|Disable built-in password manager (use 1Password extension)"
        "AutofillCreditCardEnabled|-bool|false|Disable built-in credit card autofill (use 1Password)"
        "SafeBrowsingProtectionLevel|-int|2|Enable Enhanced Safe Browsing protection (level 2)"
        "HttpsOnlyMode|-string|force_enabled|Force HTTPS-First Mode across all sites"
        "BackgroundModeEnabled|-bool|false|Disable persistent background apps when Chrome is closed"
        "MetricsReportingEnabled|-bool|false|Disable crash & usage metrics telemetry"
        "PromotionsEnabled|-bool|false|Disable Chrome promotional popups and default-browser nags"
    )

    local applied_json="[]"
    for entry in "${settings[@]}"; do
        IFS='|' read -r key type val desc <<< "$entry"
        if [[ "$dry_run" == "true" ]]; then
            [[ "$json_out" != "true" ]] && printf "  [dry-run] policy %s %s = %s  # %s\n" "$CHROME_DOMAIN" "$key" "$val" "$desc"
        else
            write_chrome_default "$key" "$type" "$val"
            [[ "$json_out" != "true" ]] && printf "  %s✅  %-28s = %-14s (%s)%s\n" "$GREEN" "$key" "$val" "$desc" "$RESET"
        fi
        if [[ "$json_out" == "true" ]]; then
            applied_json="$(jq -nc \
                --argjson arr "$applied_json" \
                --arg key "$key" \
                --arg value "$val" \
                --arg desc "$desc" \
                '$arr + [{key:$key, value:$value, desc:$desc}]')"
        fi
    done

    if [[ "$json_out" == "true" ]]; then
        jq -n --arg domain "$CHROME_DOMAIN" --argjson dry_run "$dry_run" --argjson settings "$applied_json" \
            '{ok: true, domain: $domain, dry_run: $dry_run, settings: $settings}'
    fi
}

cmd_audit() {
    local json_out="$1"
    require_catalog || return 1
    local findings_json="[]"
    local extensions_json="[]"
    local warnings=0
    local failures=0

    [[ "$json_out" != "true" ]] && printf "%s==> [Chrome Audit] Scanning installed extensions & policies across profiles...%s\n" "$BOLD" "$RESET"

    if [[ -d "$CHROME_DATA_DIR" ]]; then
        local manifest
        while IFS= read -r manifest; do
            [[ -f "$manifest" ]] || continue
            local ver_dir ext_dir ext_id prof_dir profile ver
            ver_dir="$(dirname "$manifest")"
            ext_dir="$(dirname "$ver_dir")"
            ext_id="$(basename "$ext_dir")"
            prof_dir="$(dirname "$(dirname "$ext_dir")")"
            profile="$(basename "$prof_dir")"
            ver="$(basename "$ver_dir")"
            ver="${ver%%_*}"

            [[ "$ext_id" == "Temp" ]] && continue

            local catalog_key
            catalog_key="$(jq -r --arg id "$ext_id" '.[] | select(.id == $id) | .key' "$EXT_DB" 2>/dev/null | head -n1)"

            local meta
            meta="$(jq -rc '{
                name: (.name // "unknown"),
                mv: (.manifest_version // 0),
                update_url: (.update_url // ""),
                risky_perms: (
                    ((.permissions // []) + (.optional_permissions // []) + (.host_permissions // []))
                    | map(select(type == "string"))
                    | map(select(test("^(<all_urls>|\\*://\\*/\\*|http://\\*/\\*|https://\\*/\\*|debugger|webRequestBlocking|nativeMessaging|cookies|clipboardRead|proxy|privacy|management|pageCapture|tabCapture)$")))
                    | unique
                )
            }' "$manifest" 2>/dev/null || echo '{"name":"invalid-manifest","mv":0,"update_url":"","risky_perms":[]}')"

            local ext_name mv update_url risky_csv
            ext_name="$(jq -r '.name' <<< "$meta")"
            mv="$(jq -r '.mv' <<< "$meta")"
            update_url="$(jq -r '.update_url' <<< "$meta")"
            risky_csv="$(jq -r '.risky_perms | join(",")' <<< "$meta")"

            local status="pass"
            local notes=()

            if [[ -z "$catalog_key" ]]; then
                notes+=("uncataloged")
                status="warn"
                warnings=$((warnings + 1))
            fi
            if [[ "$mv" -lt 3 ]]; then
                notes+=("MV${mv}-deprecated")
                status="warn"
                warnings=$((warnings + 1))
            fi
            if [[ -z "$update_url" ]]; then
                notes+=("sideloaded/no-update-url")
                status="fail"
                failures=$((failures + 1))
            fi
            if [[ -n "$risky_csv" ]]; then
                notes+=("perms:${risky_csv}")
                if [[ -z "$catalog_key" && "$status" != "fail" ]]; then
                    status="warn"
                fi
            fi

            local label="${catalog_key:-$ext_name}"
            local note_str="${notes[*]:-curated}"

            if [[ "$json_out" != "true" ]]; then
                if [[ "$status" == "fail" ]]; then
                    printf "  %s❌  [%s] %-20s (%s v%s) — %s%s\n" "$RED" "$profile" "$label" "$ext_id" "$ver" "$note_str" "$RESET"
                elif [[ "$status" == "warn" ]]; then
                    printf "  %s⚠️   [%s] %-20s (%s v%s) — %s%s\n" "$YELLOW" "$profile" "$label" "$ext_id" "$ver" "$note_str" "$RESET"
                else
                    printf "  %s✅  [%s] %-20s (%s v%s) — MV%s (%s)%s\n" "$GREEN" "$profile" "$label" "$ext_id" "$ver" "$mv" "$note_str" "$RESET"
                fi
            fi

            extensions_json="$(jq -nc \
                --argjson arr "$extensions_json" \
                --arg profile "$profile" \
                --arg id "$ext_id" \
                --arg key "${catalog_key:-}" \
                --arg name "$ext_name" \
                --arg version "$ver" \
                --argjson manifest_version "$mv" \
                --arg status "$status" \
                --arg notes "$note_str" \
                --argjson risky "$(jq -c '.risky_perms' <<< "$meta")" \
                '$arr + [{profile:$profile, id:$id, catalog_key:$key, name:$name, version:$version, manifest_version:$manifest_version, status:$status, notes:$notes, high_risk_permissions:$risky}]')"
        done < <(find "$CHROME_DATA_DIR" -maxdepth 5 -type f -path "*/Extensions/*/*/manifest.json" 2>/dev/null | sort)
    else
        [[ "$json_out" != "true" ]] && echo "  ℹ️   No Chrome profile directory found at $CHROME_DATA_DIR"
    fi

    local pm_val sb_val https_val bg_val
    pm_val="$(read_chrome_default PasswordManagerEnabled unset)"
    sb_val="$(read_chrome_default SafeBrowsingProtectionLevel unset)"
    https_val="$(read_chrome_default HttpsOnlyMode unset)"
    bg_val="$(read_chrome_default BackgroundModeEnabled unset)"

    if [[ "$pm_val" != "0" && "$pm_val" != "false" ]]; then
        warnings=$((warnings + 1))
        [[ "$json_out" != "true" ]] && printf "  %s⚠️   Policy PasswordManagerEnabled is '%s' (expected 0 — run: rigz tool chrome -H)%s\n" "$YELLOW" "$pm_val" "$RESET"
    else
        [[ "$json_out" != "true" ]] && printf "  %s✅  Policy PasswordManagerEnabled = 0 (delegated to 1Password)%s\n" "$GREEN" "$RESET"
    fi

    if [[ "$sb_val" == "2" ]]; then
        [[ "$json_out" != "true" ]] && printf "  %s✅  Policy SafeBrowsingProtectionLevel = 2 (Enhanced Safe Browsing)%s\n" "$GREEN" "$RESET"
    else
        [[ "$json_out" != "true" ]] && printf "  %sℹ️   Policy SafeBrowsingProtectionLevel is '%s' (run: rigz tool chrome -H for Enhanced level 2)%s\n" "$YELLOW" "$sb_val" "$RESET"
    fi

    findings_json="$(jq -nc \
        --arg pm "$pm_val" \
        --arg sb "$sb_val" \
        --arg https "$https_val" \
        --arg bg "$bg_val" \
        '{PasswordManagerEnabled:$pm, SafeBrowsingProtectionLevel:$sb, HttpsOnlyMode:$https, BackgroundModeEnabled:$bg}')"

    local overall_ok=true
    [[ "$failures" -gt 0 ]] && overall_ok=false

    if [[ "$json_out" == "true" ]]; then
        jq -n \
            --argjson ok "$overall_ok" \
            --argjson warnings "$warnings" \
            --argjson failures "$failures" \
            --argjson extensions "$extensions_json" \
            --argjson policies "$findings_json" \
            '{
                ok: $ok,
                summary: {
                    extensions_scanned: ($extensions | length),
                    warnings: $warnings,
                    failures: $failures
                },
                extensions: $extensions,
                policies: $policies
            }'
    fi

    [[ "$failures" -eq 0 ]]
}

cmd_dev() {
    local target_url="${1:-about:blank}"
    local debug_port="${2:-}"
    local dry_run="${3:-false}"
    local dev_dir="${CHROME_DEV_PROFILE_DIR:-$HOME/.cache/rigz/chrome-dev}"

    local chrome_args=(
        "--user-data-dir=$dev_dir"
        "--no-first-run"
        "--no-default-browser-check"
        "--auto-open-devtools-for-tabs"
    )

    if [[ -n "$debug_port" ]]; then
        if [[ ! "$debug_port" =~ ^[0-9]+$ ]] || (( debug_port < 1024 || debug_port > 65535 )); then
            echo "❌ Invalid --port '$debug_port' (expected TCP port 1024-65535)" >&2
            exit 1
        fi
        chrome_args+=(
            "--remote-debugging-address=127.0.0.1"
            "--remote-debugging-port=$debug_port"
        )
    fi

    chrome_args+=("$target_url")

    if [[ "$dry_run" == "true" ]]; then
        printf "  [dry-run] google-chrome"
        for a in "${chrome_args[@]}"; do
            printf " %q" "$a"
        done
        printf "\n"
        return 0
    fi

    mkdir -p "$dev_dir"
    chmod 700 "$dev_dir"
    echo "==> Launching isolated Chrome developer profile ($dev_dir)..."
    [[ -n "$debug_port" ]] && printf "  ℹ️   CDP remote debugging bound to 127.0.0.1:%s\n" "$debug_port"
    local app_path
    if app_path="$(find_chrome_app)"; then
        if [[ "$app_path" == *.app ]]; then
            open -na "$app_path" --args "${chrome_args[@]}"
        else
            "$app_path" "${chrome_args[@]}" >/dev/null 2>&1 &
        fi
    else
        echo "❌ Google Chrome not found (run: rigz tool chrome -i)" >&2
        return 1
    fi
}

action="check"
name_filter=""
cat_filter=""
install_all="false"
dev_url="about:blank"
debug_port=""
dry_run="false"
json_out="false"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            action="check"
            shift
            ;;
        -l|--list)
            action="list"
            shift
            ;;
        -i|--install)
            action="install"
            shift
            ;;
        -e|--extension|--id)
            name_filter="${2:-}"
            if [[ -z "$name_filter" ]]; then
                echo "❌ $1 requires an extension key or 32-char ID" >&2
                exit 2
            fi
            shift 2
            ;;
        -C|--category)
            cat_filter="${2:-}"
            if [[ -z "$cat_filter" ]]; then
                echo "❌ $1 requires a category (security|dev|productivity|a11y)" >&2
                exit 2
            fi
            shift 2
            ;;
        -a|--all)
            install_all="true"
            shift
            ;;
        -A|--audit)
            action="audit"
            shift
            ;;
        -L|--left)
            action="left"
            shift
            ;;
        -H|--harden)
            action="harden"
            shift
            ;;
        -V|--validate)
            action="validate"
            shift
            ;;
        -d|--dev)
            action="dev"
            if [[ -n "${2:-}" && "${2:-}" != -* ]]; then
                dev_url="$2"
                shift 2
            else
                shift
            fi
            ;;
        -p|--port)
            debug_port="${2:-}"
            if [[ -z "$debug_port" ]]; then
                echo "❌ $1 requires a port number (e.g. 9222)" >&2
                exit 2
            fi
            shift 2
            ;;
        -n|--dry-run)
            dry_run="true"
            shift
            ;;
        -j|--json)
            json_out="true"
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        -*)
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
        *)
            name_filter="$1"
            if [[ "$action" == "check" ]]; then
                action="install"
            fi
            shift
            ;;
    esac
done

case "$action" in
    validate)
        cmd_validate
        ;;
    check)
        cmd_check "$json_out"
        ;;
    list)
        cmd_list "$cat_filter" "$name_filter" "$json_out"
        ;;
    install)
        cmd_install "$name_filter" "$cat_filter" "$install_all" "$dry_run"
        ;;
    audit)
        cmd_audit "$json_out"
        ;;
    left)
        cmd_left "$json_out"
        ;;
    harden)
        cmd_harden "$dry_run" "$json_out"
        ;;
    dev)
        cmd_dev "$dev_url" "$debug_port" "$dry_run"
        ;;
esac
