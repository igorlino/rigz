#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/sec-fleet/fleet.sh
# Token-efficient multi-repository security & stack scanner across a workspace directory.

ROOT="$RIGZ_ROOT"

# shellcheck source=modules/sec-fleet/lib/fleet-analyze.sh
source "$ROOT/modules/sec-fleet/lib/fleet-analyze.sh"
# shellcheck source=modules/sec-fleet/lib/fleet-report.sh
source "$ROOT/modules/sec-fleet/lib/fleet-report.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# The extension point sec.fleet-host (docs/design.md, "Extension points"): one module can name
# the host that holds the repositories of the fleet, in the place of GitHub. Its file
# ext/sec.fleet-host.sh is sourced here. It defines the first three functions and may define
# the fourth:
#
#   fleet_host_name
#       Prints the name of the host for the messages, such as "GitLab".
#   fleet_host_base
#       Prints the start of the web address of a repository; its path follows.
#   fleet_host_list <owner>
#       Prints the path of every active repository of the owner (an organisation, a group),
#       one per line. A code other than 0 means that the host cannot be asked now; the remote
#       check is then skipped, and the function has printed the reason to the error output.
#   fleet_host_scope <value of -D>
#       Prints two lines for a value that the host knows by another name: the pattern that
#       selects the local repositories, and the owner whose repositories -R lists. It prints
#       nothing for a value that it does not know; the value is then used as it is.
#
# Without an owner the host is GitHub, asked through the gh CLI.
FLEET_HOST_NAME="GitHub"
FLEET_HOST_BASE="https://github.com/"
FLEET_HOST_OWNED=0
if extension_source sec.fleet-host; then
    for fn in fleet_host_name fleet_host_base fleet_host_list; do
        if ! declare -F "$fn" >/dev/null; then
            echo "❌ The module that claims sec.fleet-host does not define $fn (ext/sec.fleet-host.sh)." >&2
            exit 1
        fi
    done
    FLEET_HOST_OWNED=1
    FLEET_HOST_NAME="$(fleet_host_name)"
    FLEET_HOST_BASE="$(fleet_host_base)"
fi

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RESET=$'\033[0m'
    BOLD=$'\033[1m'
    RED=$'\033[31m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
    CYAN=$'\033[36m'
    MAGENTA=$'\033[35m'
    DIM=$'\033[2m'
else
    RESET=""
    BOLD=""
    RED=""
    GREEN=""
    YELLOW=""
    CYAN=""
    MAGENTA=""
    DIM=""
fi

show_usage() {
    cat <<'EOF'
Usage: rigz sec fleet [OPTIONS]

Options:
  -D, --domain <substr>   Filter repositories by git remote URL substring or GitHub owner/org
  -l, --lang <stack>      Filter/scan for language or ecosystem (python|node|go|java|rust|terraform|docker)
  -p, --pattern <regex>   Search tracked files (excluding docs/locks/assets) with git grep -E
  -r, --root <dir>        Workspace directory containing child repos to scan (default: current directory $PWD)
  -R, --remote            Query GitHub CLI (gh) to detect remote owner/org repositories missing locally
  -a, --all               Include repositories with zero matches in output
  -j, --json              Output structured JSON array (compact, token-efficient for agents)
  -m, --markdown          Output structured Markdown assessment report
  -h, --help              Show this help message

Examples:
  rigz sec fleet -l python
  rigz sec fleet -l python -m
  rigz sec fleet -D github.com/myorg -l node -R
  rigz sec fleet -p 'urllib3|requests' -j
EOF
}

domain_filter=""
lang_filter=""
grep_pattern=""
scan_root="$PWD"
check_remote=false
show_all=false
json_out=false
md_out=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        -D|--domain)
            domain_filter="${2:-}"
            shift 2
            ;;
        -l|--lang)
            lang_filter="$(printf '%s' "${2:-}" | tr '[:upper:]' '[:lower:]')"
            shift 2
            ;;
        -p|--pattern)
            grep_pattern="${2:-}"
            shift 2
            ;;
        -r|--root)
            scan_root="${2:-}"
            shift 2
            ;;
        -R|--remote)
            check_remote=true
            shift
            ;;
        -a|--all)
            show_all=true
            shift
            ;;
        -j|--json)
            json_out=true
            shift
            ;;
        -m|--markdown)
            md_out=true
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "❌ Unknown option: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

if [[ ! -d "$scan_root" ]]; then
    echo "❌ Workspace directory does not exist: $scan_root" >&2
    exit 1
fi
scan_root="$(cd -- "$scan_root" && pwd)"

child_repo_count=0
for _gd in "$scan_root"/*/.git; do
    [[ -e "$_gd" ]] && child_repo_count=$((child_repo_count + 1))
done
if [[ "$child_repo_count" -eq 0 ]]; then
    echo "❌ No child git repositories found in $scan_root." >&2
    echo "   Run 'rigz sec fleet' from a workspace root containing cloned repositories (e.g. ~/projects), or pass -r <dir>." >&2
    exit 1
fi

domain_regex="$domain_filter"
remote_owner="${domain_filter#github.com/}"
remote_owner="${remote_owner#/}"
remote_owner="${remote_owner%/}"
if [[ "$FLEET_HOST_OWNED" == 1 ]]; then
    remote_owner="${domain_filter#/}"
    remote_owner="${remote_owner%/}"
    if [[ -n "$domain_filter" ]] && declare -F fleet_host_scope >/dev/null; then
        scope="$(fleet_host_scope "$domain_filter")" || scope=""
        if [[ -n "$scope" ]]; then
            domain_regex="${scope%%$'\n'*}"
            remote_owner="${scope#*$'\n'}"
            remote_owner="${remote_owner%%$'\n'*}"
        fi
    fi
fi

configure_lang_filter

JSON_RESULTS="[]"
local_remotes=""
total_repos=0
matched_repos=0
risky_repos=0
fleet_max_ver="$(detect_fleet_max_version "$scan_root" "$domain_regex" "$lang_filter")"

[[ "$json_out" != "true" && "$md_out" != "true" ]] && printf "${BOLD}==> [Fleet Scan] Scanning %s${RESET}%s%s%s\n" \
    "$scan_root" \
    "${domain_filter:+ (domain: $domain_filter)}" \
    "${lang_filter:+ (lang: $lang_filter)}" \
    "${grep_pattern:+ (pattern: $grep_pattern)}"

for gitdir in "$scan_root"/*/.git; do
    [[ -e "$gitdir" ]] || continue
    repo_dir="$(dirname "$gitdir")"
    repo_name="$(basename "$repo_dir")"
    remote_url="$(git -C "$repo_dir" config --get remote.origin.url 2>/dev/null || true)"

    if [[ -n "$domain_regex" ]] && ! grep -qE "$domain_regex" <<<"$remote_url"; then
        continue
    fi

    total_repos=$((total_repos + 1))
    local_remotes+="$remote_url"$'\n'

    files_out=""
    refs_out=""
    imports_out=""
    third_party_out=""
    VERSIONS_OUT=""
    RISKS_OUT=""
    pattern_out=""

    if [[ -n "$lang_file_regex" ]]; then
        files_out="$(git -C "$repo_dir" ls-files 2>/dev/null | grep -E "$lang_file_regex" | grep -vE '^\.agents/' || true)"
        # shellcheck disable=SC2086
        refs_out="$(git -C "$repo_dir" grep -nE "$lang_code_regex" -- \
            . ':!.agents' ':!*.md' ':!*lock*' ':!*.gitignore' ':!*.java' ':!*.svg' ':!*.png' ':!*.jpg' ':!*.bz2' ':!*.gz' ':!*.jar' ':!*.json' ':!*.min.*' ':!static/*' ':!internal/static/*' ':!api-doc/*' $lang_exclude_ext 2>/dev/null | cut -c1-160 | head -n 20 || true)"
        if [[ "$lang_filter" == "python" && -n "$files_out" ]]; then
            imports_out="$(extract_py_imports "$repo_dir" "$files_out")"
            third_party_out="$(extract_py_third_party "$files_out" "$imports_out")"
        fi
    fi

    if [[ -n "$grep_pattern" ]]; then
        pattern_out="$(git -C "$repo_dir" grep -inE "$grep_pattern" -- \
            . ':!.agents' ':!*.svg' ':!*.png' ':!*.jpg' ':!*.bz2' ':!*.gz' ':!*.jar' ':!*.min.*' 2>/dev/null | cut -c1-160 | head -n 25 || true)"
    fi

    has_hit=false
    if [[ -z "$lang_filter" && -z "$grep_pattern" ]]; then
        has_hit=true
    elif [[ -n "$files_out" || -n "$refs_out" || -n "$pattern_out" ]]; then
        has_hit=true
    fi

    tier="$(classify_tier "$files_out" "$refs_out")"

    if [[ "$has_hit" == "true" ]]; then
        matched_repos=$((matched_repos + 1))
        extract_versions_and_risks "$repo_dir" "$lang_filter" "$files_out" "$refs_out" "$third_party_out" "$fleet_max_ver"
        [[ -n "$RISKS_OUT" ]] && risky_repos=$((risky_repos + 1))
    elif [[ "$show_all" != "true" ]]; then
        continue
    fi

    files_json="$(printf '%s' "$files_out" | jq -Rsc 'split("\n") | map(select(length > 0))')"
    refs_json="$(printf '%s' "$refs_out" | jq -Rsc 'split("\n") | map(select(length > 0))')"
    imp_json="$(printf '%s' "$imports_out" | jq -Rsc 'split(",") | map(select(length > 0))')"
    tp_json="$(printf '%s' "$third_party_out" | jq -Rsc 'split(",") | map(select(length > 0))')"
    ver_json="$(printf '%s' "$VERSIONS_OUT" | jq -Rsc 'split("\n") | map(select(length > 0))')"
    risk_json="$(printf '%s' "$RISKS_OUT" | jq -Rsc 'split("\n") | map(select(length > 0))')"
    pat_json="$(printf '%s' "$pattern_out" | jq -Rsc 'split("\n") | map(select(length > 0))')"
    JSON_RESULTS="$(jq -nc \
        --argjson arr "$JSON_RESULTS" \
        --arg repo "$repo_name" \
        --arg path "$repo_dir" \
        --arg remote "$remote_url" \
        --arg tier "$tier" \
        --argjson matched "$has_hit" \
        --argjson files "$files_json" \
        --argjson imports "$imp_json" \
        --argjson thirdParty "$tp_json" \
        --argjson versions "$ver_json" \
        --argjson risks "$risk_json" \
        --argjson refs "$refs_json" \
        --argjson matches "$pat_json" \
        '$arr + [{
            repo: $repo,
            path: $path,
            remote: $remote,
            tier: $tier,
            matched: $matched,
            files: $files,
            references: $refs
        }
        + (if ($versions | length) > 0 then {versions: $versions} else {} end)
        + (if ($imports | length) > 0 then {imports: $imports} else {} end)
        + (if ($thirdParty | length) > 0 then {thirdPartyImports: $thirdParty} else {} end)
        + (if ($risks | length) > 0 then {risks: $risks} else {} end)
        + (if ($matches | length) > 0 then {patternMatches: $matches} else {} end)]')"

    if [[ "$json_out" != "true" && "$md_out" != "true" ]]; then
        print_repo_cli "$repo_name" "$tier" "$remote_url" "$has_hit" \
            "$VERSIONS_OUT" "$RISKS_OUT" "$files_out" "$imports_out" "$third_party_out" "$refs_out" "$pattern_out"
    fi
done

missing_remote_json="[]"
if [[ "$check_remote" == "true" && -n "$remote_owner" ]]; then
    remote_asked=0
    remote_projects=""
    if [[ "$FLEET_HOST_OWNED" == 1 ]]; then
        if remote_projects="$(fleet_host_list "$remote_owner")"; then remote_asked=1; fi
    elif command -v gh &>/dev/null; then
        remote_projects="$(gh repo list "$remote_owner" --no-archived --limit 100 --json nameWithOwner --jq '.[].nameWithOwner' 2>/dev/null || true)"
        remote_asked=1
    fi
    if [[ "$remote_asked" -eq 1 ]]; then
        missing_list=""
        while IFS= read -r proj_path; do
            [[ -z "$proj_path" ]] && continue
            if ! grep -qE "(^|[/:])${proj_path}(\\.git)?$" <<<"$local_remotes"; then
                missing_list+="$proj_path"$'\n'
            fi
        done <<< "$remote_projects"
        missing_remote_json="$(printf '%s' "$missing_list" | jq -Rsc 'split("\n") | map(select(length > 0))')"
        if [[ "$json_out" != "true" && "$md_out" != "true" ]]; then
            missing_count="$(printf '%s' "$missing_remote_json" | jq 'length')"
            if [[ "$missing_count" -gt 0 ]]; then
                printf "\n  ${YELLOW}⚠️  %d remote %s repository(s) in '%s' not cloned locally:${RESET}\n" "$missing_count" "$FLEET_HOST_NAME" "$remote_owner"
                while IFS= read -r mp; do
                    [[ -n "$mp" ]] && printf "      ${RED}•${RESET} %s%s\n" "$FLEET_HOST_BASE" "$mp"
                done <<< "$missing_list"
            else
                printf "\n  ${GREEN}✅ All active remote repositories in '%s' are cloned locally.${RESET}\n" "$remote_owner"
            fi
        fi
    elif [[ "$json_out" != "true" && "$md_out" != "true" && "$FLEET_HOST_OWNED" == 1 ]]; then
        printf "\n  %s⚠️  Skipped remote repository check (%s could not be asked).%s\n" "$YELLOW" "$FLEET_HOST_NAME" "$RESET"
    elif [[ "$json_out" != "true" && "$md_out" != "true" ]]; then
        printf "\n  %s⚠️  Skipped remote repository check (install and authenticate 'gh' CLI).%s\n" "$YELLOW" "$RESET"
    fi
fi

build_fleet_report_json

if [[ "$json_out" == "true" ]]; then
    printf '%s\n' "$FULL_JSON"
elif [[ "$md_out" == "true" ]]; then
    render_fleet_markdown
else
    render_fleet_cli_summary
fi
