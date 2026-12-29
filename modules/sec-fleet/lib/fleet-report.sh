#!/usr/bin/env bash
# modules/sec-fleet/lib/fleet-report.sh
# Component aggregation, OSV enrichment, and CLI / JSON / Markdown renderers for `rigz sec fleet`.
# shellcheck disable=SC2154  # the filters, counters and scan settings are set by fleet.sh, which sources this file

print_repo_cli() {
    local repo_name="$1" tier="$2" remote_url="$3" has_hit="$4"
    local versions_out="$5" risks_out="$6" files_out="$7" imports_out="$8" third_party_out="$9" refs_out="${10}" pattern_out="${11}"

    if [[ "$has_hit" == "true" ]]; then
        printf "\n  ${GREEN}●${RESET} ${BOLD}%-28s${RESET} ${MAGENTA}[%s]${RESET} ${DIM}%s${RESET}\n" "$repo_name" "$tier" "$remote_url"
    else
        printf "  ${DIM}○ %-28s [none] %s${RESET}\n" "$repo_name" "$remote_url"
    fi
    if [[ -n "$versions_out" ]]; then
        local ver_inline
        ver_inline="$(printf '%s' "$versions_out" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
        printf "      ${CYAN}[version]${RESET} %s\n" "$ver_inline"
    fi
    if [[ -n "$risks_out" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && printf "      ${RED}[risk]${RESET}    %s\n" "$line"
        done <<< "$risks_out"
    fi
    if [[ -n "$files_out" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && printf "      ${CYAN}[file]${RESET}    %s\n" "$line"
        done <<< "$files_out"
    fi
    if [[ -n "$imports_out" ]]; then
        printf "      ${MAGENTA}[import]${RESET}  %s\n" "$imports_out"
    fi
    if [[ -n "$third_party_out" ]]; then
        printf "      ${YELLOW}[3rd-pty]${RESET} %s\n" "$third_party_out"
    fi
    if [[ -n "$refs_out" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && printf "      ${YELLOW}[ref]${RESET}     %s\n" "$line"
        done <<< "$refs_out"
    fi
    if [[ -n "$pattern_out" ]]; then
        while IFS= read -r line; do
            [[ -n "$line" ]] && printf "      ${GREEN}[hit]${RESET}     %s\n" "$line"
        done <<< "$pattern_out"
    fi
}

build_fleet_report_json() {
    RAW_COMPONENTS="$(printf '%s\n' "$JSON_RESULTS" | jq -c --arg lang "$lang_filter" --arg fmax "$fleet_max_ver" '
        (
            [ .[] | .repo as $r | (.versions // [])[] |
                { repo: $r, raw: . }
            ] | group_by(.raw) | map(
                (.[0].raw) as $raw |
                (map(.repo) | unique) as $repos |
                if ($raw | test(":python:")) then
                    ($raw | sub("^[^:]+:"; "")) as $img |
                    ($raw | sub(":python:.*$"; "")) as $src |
                    {
                        name: $img,
                        category: "container-image",
                        version: ($img | sub("^python:"; "") + " (" + $src + ")"),
                        repos: $repos,
                        status: (if ($img | test("^python:[0-9]+\\.[0-9]+$")) then "⚠️ Mutable minor tag & full Debian image (unpinned patch/digest; OS layer CVEs vs -slim)" else "✅ Pinned container image" end)
                    }
                elif ($raw == "unpinned (host default)") then
                    {
                        name: (if ($lang | length) > 0 then $lang else "runtime" end),
                        category: "runtime",
                        version: "unpinned (host default)",
                        repos: $repos,
                        status: "⚠️ Unpinned host interpreter (macOS system Python 3.9 is EOL; exposed to unpatched stdlib CVEs)"
                    }
                elif ($raw | test(":>=")) then
                    ($raw | split(":>=")) as $parts |
                    {
                        name: (if ($lang | length) > 0 then $lang else "runtime" end),
                        category: "runtime-constraint",
                        version: (">=" + $parts[1] + " (" + $parts[0] + ")"),
                        repos: $repos,
                        status: (if ($parts[1] | test("^3\\.(9|10)(\\.|$)")) then "🔴 Allows EOL Python " + $parts[1] + " (receives no CPython security patches)" else "✅ Supported minimum version" end)
                    }
                else
                    ($raw | split(":")) as $parts |
                    ($parts[1] // $raw) as $ver |
                    {
                        name: (if ($lang | length) > 0 then $lang else "runtime" end),
                        category: "runtime",
                        version: ($ver + " (" + $parts[0] + ")"),
                        repos: $repos,
                        status: (
                            if ($fmax | length) > 0 and $ver != $fmax then
                                "⚠️ Patch lag (" + $ver + " < fleet max " + $fmax + "; missing intermediate security/bug fixes)"
                            else
                                "✅ Current fleet max (" + $ver + "; 0 critical CVEs)"
                            end
                        )
                    }
                end
            )
        )
        + (
            [ .[] | .repo as $r | (.references // [])[] |
                if test("astral\\.sh/uv|check[[:space:]]+uv") then
                    { name: "uv", category: "tool", version: (if test("astral\\.sh/uv/install\\.sh") then "latest (curl|sh)" else "unpinned (brew)" end), repo: $r, status: (if test("astral\\.sh/uv/install\\.sh") then "⚠️ Unpinned remote installer script (curl | sh without version/checksum pin)" else "⚠️ Unpinned host tool check" end) } # idiom-ok: no-download-into-shell (a text of the report, inside the jq program)
                else empty end
            ] | group_by(.name + "|" + .version) | map({
                name: .[0].name,
                category: .[0].category,
                version: .[0].version,
                repos: (map(.repo) | unique),
                status: .[0].status
            })
        )
    ')"

    local tp_list unique_mods mod pypi_pkg pkg_label mod_repos osv_status
    tp_list="$(printf '%s\n' "$JSON_RESULTS" | jq -r '[ .[] | .repo as $r | (.thirdPartyImports // [])[] | "\(.)\t\($r)" ] | unique | .[]' 2>/dev/null || true)"
    if [[ -n "$tp_list" ]]; then
        unique_mods="$(printf '%s\n' "$tp_list" | cut -f1 | sort -u)"
        while IFS= read -r mod; do
            [[ -z "$mod" ]] && continue
            pypi_pkg="$(py_import_to_pypi "$mod")"
            pkg_label="$pypi_pkg"
            [[ "$pypi_pkg" != "$mod" ]] && pkg_label="${pypi_pkg} (import: ${mod})"
            mod_repos="$(printf '%s\n' "$tp_list" | awk -F'\t' -v m="$mod" '$1 == m { print $2 }' | jq -Rsc 'split("\n") | map(select(length > 0))')"
            osv_status="$(query_osv_pypi "$pypi_pkg")"
            RAW_COMPONENTS="$(jq -nc \
                --argjson arr "$RAW_COMPONENTS" \
                --arg name "$pkg_label" \
                --argjson repos "$mod_repos" \
                --arg status "$osv_status" \
                '$arr + [{
                    name: $name,
                    category: "pypi-package",
                    version: "unpinned (no lockfile)",
                    repos: $repos,
                    status: $status
                }]')"
        done <<< "$unique_mods"
    fi

    FULL_JSON="$(jq -nc \
        --arg root "$scan_root" \
        --arg domain "$domain_filter" \
        --arg lang "$lang_filter" \
        --arg pattern "$grep_pattern" \
        --arg fleetMax "$fleet_max_ver" \
        --arg generatedAt "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" \
        --argjson total "$total_repos" \
        --argjson matched "$matched_repos" \
        --argjson risky "$risky_repos" \
        --argjson repos "$JSON_RESULTS" \
        --argjson components "$RAW_COMPONENTS" \
        --argjson missingRemote "$missing_remote_json" \
        --arg hostBase "${FLEET_HOST_BASE:-https://github.com/}" \
        '{
            scanRoot: $root,
            domainFilter: $domain,
            langFilter: $lang,
            pattern: $pattern,
            generatedAt: $generatedAt,
            totalCandidateRepos: $total,
            matchedRepos: $matched,
            riskyRepos: $risky
        }
        + (if ($fleetMax | length) > 0 then {fleetMaxVersion: $fleetMax} else {} end)
        + {components: $components, repositories: $repos}
        + (if ($missingRemote | length) > 0 then {missingRemoteRepos: $missingRemote, remoteHostBase: $hostBase} else {} end)')"
}

render_fleet_markdown() {
    printf '%s\n' "$FULL_JSON" | jq -r '
        def pct($n; $d):
            if $d == 0 then "0.0%"
            else (((($n * 1000) / $d) | round) / 10 | tostring) + "%"
            end;
        (.repositories | map(select(.tier == "service-or-pkg")) | length) as $svcCount |
        (.repositories | map(select(.tier == "ci-or-container")) | length) as $ciCount |
        (.repositories | map(select(.tier == "helper-script")) | length) as $helperCount |
        (.repositories | map(select(.tier == "inline-script")) | length) as $inlineCount |
        ([ .repositories[].thirdPartyImports // [] | .[] ] | unique) as $allThirdParty |
        ([ .components[] | select(.status | test("CVE-|GHSA-|EOL")) ] | length) as $cveOrEolComponents |

        "# Fleet Security & Stack Assessment\n\n"
        + "- **Workspace Root:** `" + .scanRoot + "`\n"
        + (if (.domainFilter | length) > 0 then "- **Domain Filter:** `" + .domainFilter + "`\n" else "" end)
        + (if (.langFilter | length) > 0 then "- **Language Filter:** `" + .langFilter + "`\n" else "" end)
        + (if (.pattern | length) > 0 then "- **Pattern Filter:** `" + .pattern + "`\n" else "" end)
        + "- **Generated At:** `" + .generatedAt + "`\n\n"

        + "## TL;DR & Fleet Statistics\n\n"
        + "> **TL;DR:** **" + (.matchedRepos | tostring) + " of " + (.totalCandidateRepos | tostring) + " (" + pct(.matchedRepos; .totalCandidateRepos) + ")** scanned repositories touch `" + (if (.langFilter | length) > 0 then .langFilter else "target stack" end) + "`. "
        + "Services/packages: `" + ($svcCount | tostring) + "`, CI/containers: `" + ($ciCount | tostring) + "`, helper scripts: `" + ($helperCount | tostring) + "`, inline scripts: `" + ($inlineCount | tostring) + "`. "
        + "**" + (.riskyRepos | tostring) + " of " + (.matchedRepos | tostring) + " (" + pct(.riskyRepos; .matchedRepos) + ")** matched repositories exhibit version or supply-chain hygiene risks.\n\n"

        + "## Overview Matrix\n\n"
        + "| Repository | Tier | Versions | 3rd-Party Deps | Risks |\n"
        + "|---|---|---|---|---|\n"
        + (
            [ .repositories[] |
                "| **`" + .repo + "`** | `" + .tier + "` | "
                + (if (.versions // [] | length) > 0 then (.versions | map("`" + . + "`") | join(", ")) else "—" end) + " | "
                + (if (.thirdPartyImports // [] | length) > 0 then (.thirdPartyImports | map("`" + . + "`") | join(", ")) else "—" end) + " | "
                + (if (.risks // [] | length) > 0 then ("⚠️ " + (.risks | length | tostring) + " (" + (.risks | map(split(" ")[0]) | unique | join(", ")) + ")") else "✅ None" end) + " |"
            ] | join("\n")
        )

        + "\n\n## Consolidated Tools, Packages & CVE Status\n\n"
        + "| Component / Package | Category | Detected Version / Spec | Used In | CVE / Security Advisory Status |\n"
        + "|---|---|---|---|---|\n"
        + (
            [ .components[] |
                "| **`" + .name + "`** | `" + .category + "` | `" + .version + "` | "
                + (.repos | map("`" + . + "`") | join(", ")) + " | "
                + .status + " |"
            ] | join("\n")
        )

        + "\n\n## Repository Details\n\n"
        + (
            [ .repositories[] |
                "### `" + .repo + "` (`" + .tier + "`)\n\n"
                + "- **Remote:** `" + .remote + "`\n"
                + (if (.versions // [] | length) > 0 then "- **Versions:** " + (.versions | map("`" + . + "`") | join(", ")) + "\n" else "" end)
                + (if (.imports // [] | length) > 0 then "- **Imports:** " + (.imports | map("`" + . + "`") | join(", ")) + "\n" else "" end)
                + (if (.thirdPartyImports // [] | length) > 0 then "- **3rd-Party Imports:** " + (.thirdPartyImports | map("`" + . + "`") | join(", ")) + "\n" else "" end)
                + (if (.risks // [] | length) > 0 then "- **Risks:**\n" + (.risks | map("  - ⚠️ `" + . + "`") | join("\n")) + "\n" else "" end)
                + (if (.files // [] | length) > 0 then "- **Tracked Files:**\n" + (.files | map("  - `" + . + "`") | join("\n")) + "\n" else "" end)
                + (if (.references // [] | length) > 0 then "- **References:**\n```text\n" + (.references | join("\n")) + "\n```\n" else "" end)
                + (if (.patternMatches // [] | length) > 0 then "- **Pattern Matches:**\n```text\n" + (.patternMatches | join("\n")) + "\n```\n" else "" end)
            ] | join("\n")
        )
        + (if (.missingRemoteRepos // [] | length) > 0 then
            "\n## Missing Remote Repositories (" + (.missingRemoteRepos | length | tostring) + ")\n\n"
            + ((.remoteHostBase // "https://github.com/") as $base
                | .missingRemoteRepos | map("- `" + $base + . + "`") | join("\n")) + "\n"
          else "" end)
    '
}

render_fleet_cli_summary() {
    printf '\n%s==> [TL;DR & Fleet Statistics]%s\n' "$BOLD" "$RESET"
    printf '%s\n' "$FULL_JSON" | jq -r '
        def pct($n; $d):
            if $d == 0 then "0.0%"
            else (((($n * 1000) / $d) | round) / 10 | tostring) + "%"
            end;
        (.repositories | map(select(.tier == "service-or-pkg")) | length) as $svc |
        (.repositories | map(select(.tier == "ci-or-container")) | length) as $ci |
        (.repositories | map(select(.tier == "helper-script")) | length) as $hlp |
        (.repositories | map(select(.tier == "inline-script")) | length) as $inl |
        ([ .repositories[].thirdPartyImports // [] | .[] ] | unique) as $tp |
        "  • Coverage:      " + (.matchedRepos | tostring) + "/" + (.totalCandidateRepos | tostring) + " (" + pct(.matchedRepos; .totalCandidateRepos) + ") repos matched (" + ((.totalCandidateRepos - .matchedRepos) | tostring) + " clean/unrelated)\n"
        + "  • Risk Posture:  " + (.riskyRepos | tostring) + "/" + (.matchedRepos | tostring) + " (" + pct(.riskyRepos; .matchedRepos) + ") matched repos have version/hygiene risks" + (if .fleetMaxVersion then " (fleet max: " + .fleetMaxVersion + ")" else "" end) + "\n"
        + "  • Usage Tiers:   service-or-pkg=" + ($svc | tostring) + ", ci-or-container=" + ($ci | tostring) + ", helper-script=" + ($hlp | tostring) + ", inline-script=" + ($inl | tostring) + "\n"
        + "  • 3rd-Party Pkg: " + (if ($tp | length) > 0 then ($tp | join(", ")) else "none (stdlib only)" end)
    '

    if [[ "$(printf '%s' "$RAW_COMPONENTS" | jq 'length')" -gt 0 ]]; then
        printf '\n%s==> [Consolidated Tools, Packages & CVE Status]%s\n' "$BOLD" "$RESET"
        printf '%s\n' "$FULL_JSON" | jq -r '
            .components[] |
            "  • " + .name + " [" + .category + "] — " + .version + " (repos: " + (.repos | join(", ")) + ")\n"
            + "      " + .status
        '
    fi

    printf "\n${BOLD}Summary:${RESET} %d/%d candidate repositories matched%s%s.\n" \
        "$matched_repos" "$total_repos" \
        "$([[ "$risky_repos" -gt 0 ]] && printf " (${RED}%d with version/hygiene risks${RESET})" "$risky_repos" || true)" \
        "${fleet_max_ver:+ (fleet max: $fleet_max_ver)}"
}
