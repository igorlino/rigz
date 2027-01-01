#!/usr/bin/env bash
# lib/pkgdiff.sh
# Package versions before and after an update, for the summary of lib/report.sh (source that
# first): Homebrew formulae and casks, global npm packages, and the agent CLI casks. SOURCE this file.
#
# Portable: it runs on macOS too (stock macOS bash 3.2, BSD awk and sort).

# Prints "<name> <version>" for every Homebrew formula and cask, the newest version when several are kept.
# brew lists the rest and exits 1 when one package is broken (e.g. a cask folder without a version).
# The list is only for the summary, so that must not end a hook that runs with set -e and pipefail.
brew_versions() {
    command -v brew &>/dev/null || return 0
    { brew list --formula --versions || true; brew list --cask --versions || true; } 2>/dev/null | awk '{ print $1, $NF }' | sort -u
}

# Records each Homebrew package whose version differs between snapshots $1 and $2.
note_brew_upgrades() {
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && note_upgraded "$line"
    done < <(awk 'NR == FNR { old[$1] = $2; next } ($1 in old) && old[$1] != $2 { printf "%-24s %s -> %s\n", $1, old[$1], $2 }' \
        <(printf '%s\n' "$1") <(printf '%s\n' "$2"))
}

# Prints "<package> <version>" for each global npm package (top level only).
npm_globals() {
    # npm ls exits non-zero on a problem it still lists (e.g. an extraneous package): keep its output.
    { npm ls -g --depth=0 --json 2>/dev/null || true; } | jq -r '.dependencies // {} | to_entries[] | "\(.key) \(.value.version)"' 2>/dev/null | sort || true
}

# Records the global npm packages that snapshots $1 and $2 show as upgraded or removed. npm's own
# "removed 8 packages" counts dependencies too, and names none of them.
note_npm_changes() {
    local line
    # An empty snapshot means npm or jq could not list the packages: a diff would call them all removed.
    [[ -n "$1" && -n "$2" ]] || return 0
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        printf "  %s\n" "$line"
        note_upgraded "$line"
    done < <(awk 'NR == FNR { old[$1] = $2; next } { new[$1] = $2 }
        END {
            for (p in old) {
                if (!(p in new)) printf "%-24s %s removed\n", "npm/" p, old[p]
                else if (old[p] != new[p]) printf "%-24s %s -> %s\n", "npm/" p, old[p], new[p]
            }
        }' <(printf '%s\n' "$1") <(printf '%s\n' "$2") | sort)
}

# Upgrades Homebrew cask $2 for agent CLI $1 and prints its version before and after: the plain
# `brew upgrade --cask` often upgraded it already, and "Updating..." alone says nothing.
upgrade_agent_cask() {
    local label="$1" cask="$2" before after
    before="$({ brew list --cask --versions "$cask" 2>/dev/null || true; } | awk '{ print $NF }')"
    try_step "brew upgrade --cask $cask" run_quiet brew upgrade --cask --no-ask --quiet "$cask"
    after="$({ brew list --cask --versions "$cask" 2>/dev/null || true; } | awk '{ print $NF }')"
    if [[ -n "$before" && "$before" != "$after" ]]; then
        printf "  ⬆️   %-26s %s -> %s\n" "$label" "$before" "$after"
    else
        printf "  ✅  %-26s %s (current)\n" "$label" "${after:-?}"
    fi
}
