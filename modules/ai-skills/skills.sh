#!/usr/bin/env bash
# Manage bundled and global agent skills for Claude Code, OpenAI Codex, Antigravity, and Copilot
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
# skills/ holds the skills this repo ships. .agents/skills/ holds the repo-local ones for agents working
# on this repo (metadata.scope: repo, never installed); it is read only to name them. skills/ wins a clash.
# The skill of the CLI is in skills/; a skill that belongs to one module is in that module.
SKILLS_SRC_DIRS=("$ROOT/skills")
for _skills_dir in "$ROOT"/modules/*/skills; do
    [[ -d "$_skills_dir" ]] && SKILLS_SRC_DIRS+=("$_skills_dir")
done
unset _skills_dir
SKILLS_SRC_DIRS+=("$ROOT/.agents/skills")
# Skills from other repositories: installed with the skills CLI, never copied into skills/.
# shellcheck source=lib/lists.sh
source "$RIGZ_LIB/lists.sh"
EXTERNAL_SKILLS_FILE="${RIGZ_EXTERNAL_SKILLS_FILE:-$(rigz_list "$ROOT/modules/ai-skills/data/external-skills.json")}"

# One real copy: ~/.agents/skills (read by Antigravity, Copilot and Codex). Claude Code reads only
# ~/.claude/skills, so that is a symlink to it. ~/.codex/skills holds only Codex's own .system
# skills: Codex 0.171+ also reads ~/.agents/skills, so a copy there makes it load the skill twice.
AGENTS_ROOT="$HOME/.agents/skills"
CLAUDE_ROOT="$HOME/.claude/skills"
CODEX_ROOT="$HOME/.codex/skills"
# Legacy targets no agent reads (Antigravity CLI loads ~/.agents/skills); cleaned on install/uninstall
LEGACY_ROOTS=(
    "$HOME/.gemini/skills"
    "$HOME/.agy/skills"
)

show_usage() {
    cat <<'EOF'
Usage: rigz ai skills [OPTIONS]

Manage bundled and global agent skills in ~/.agents/skills, read by Antigravity, Copilot CLI and Codex.
~/.claude/skills is kept as a symlink to it for Claude Code; a copy in ~/.codex/skills that duplicates
a skill of ~/.agents/skills is removed, since Codex would load it twice (its own .system stays).

Options:
  -l, --list          List bundled and external skills and their global install status (default)
  -i, --install       Install/sync bundled skills and the external ones of modules/ai-skills/data/external-skills.json into ~/.agents/skills, link ~/.claude/skills, and sync the sbx skill store
  -c, --check         Validate SKILL.md structure, line counts, global drift, the ~/.claude/skills link, and Codex duplicates
  -u, --uninstall     Remove bundled and external skills from global agent directories
  -p, --prune         Remove the external skills that left the list (of rigz or of an overlay) and are
                      still installed, after a question
  -y, --yes           With -p: remove without the question
  -a, --add <repo>    Install a community skill globally via npx skills add
  -s, --skill <skill> Scope install, check, or uninstall to a single skill name (bundled or external)

Skills whose SKILL.md sets `metadata.scope: repo` stay in the repo and are never installed globally.
Skills with `metadata.scope: optional`, and external skills with "optional": true (e.g.
camoufox-assistant), install only by name (-s) or through their bundle (rigz ai mcp -i); once
installed they are checked and updated like the others.
External skills (modules/ai-skills/data/external-skills.json) live in other repositories and are installed with
`npx skills add <repo> --skill <name> -g -y -a universal`, so they need Node.js and the network.
  --help, -h          Show this help message
EOF
}

extract_frontmatter_field() {
    local file="$1"
    local key="$2"
    awk -v k="$key" '
        NR == 1 && /^---[[:space:]]*$/ { in_fm = 1; next }
        in_fm && /^---[[:space:]]*$/ { exit }
        in_fm && $0 ~ "^[[:space:]]*" k ":[[:space:]]*" {
            sub("^[[:space:]]*" k ":[[:space:]]*", "", $0)
            gsub(/^["'\'']|["'\'']$/, "", $0)
            print $0
            exit
        }
    ' "$file"
}

# A skill with `metadata.scope: repo` stays in this repo: never installed, checked, or counted as global.
# claude_link_state prints ok, missing, dir, file, or other:<target> for ~/.claude/skills.
claude_link_state() {
    if [[ -L "$CLAUDE_ROOT" ]]; then
        local want got
        want="$(readlink -f "$AGENTS_ROOT" 2>/dev/null || printf '%s' "$AGENTS_ROOT")"
        got="$(readlink -f "$CLAUDE_ROOT" 2>/dev/null || true)"
        if [[ -n "$got" && "$got" == "$want" ]]; then echo ok; else echo "other:$(readlink "$CLAUDE_ROOT")"; fi
    elif [[ -d "$CLAUDE_ROOT" ]]; then
        echo dir
    elif [[ -e "$CLAUDE_ROOT" ]]; then
        echo file
    else
        echo missing
    fi
}

# ensure_claude_link makes ~/.claude/skills a symlink to ~/.agents/skills. A real directory is migrated:
# entries that ~/.agents/skills lacks move there, and the rest is kept as a dated backup, never deleted.
ensure_claude_link() {
    local state backup="" moved=0 entry name
    state="$(claude_link_state)"
    [[ "$state" == ok ]] && { echo "  ✅  ~/.claude/skills -> ~/.agents/skills"; return 0; }
    mkdir -p "$AGENTS_ROOT" "$(dirname "$CLAUDE_ROOT")"
    case "$state" in
        other:*)
            echo "  ℹ️   ~/.claude/skills pointed to ${state#other:}; relinking"
            rm -f "$CLAUDE_ROOT"
            ;;
        dir|file)
            if [[ "$state" == dir ]]; then
                shopt -s dotglob nullglob
                for entry in "$CLAUDE_ROOT"/*; do
                    name="$(basename "$entry")"
                    if [[ ! -e "$AGENTS_ROOT/$name" ]]; then
                        mv "$entry" "$AGENTS_ROOT/$name"
                        moved=$((moved + 1))
                    fi
                done
                shopt -u dotglob nullglob
            fi
            if [[ "$state" == dir ]] && rmdir "$CLAUDE_ROOT" 2>/dev/null; then
                :
            else
                backup="$CLAUDE_ROOT.pre-link-$(date +%Y%m%d-%H%M%S)"
                mv "$CLAUDE_ROOT" "$backup"
            fi
            ;;
    esac
    ln -s "$AGENTS_ROOT" "$CLAUDE_ROOT"
    printf "  ✅  Linked ~/.claude/skills -> ~/.agents/skills"
    [[ "$moved" -gt 0 ]] && printf " (moved %d entr%s from the old directory)" "$moved" "$([[ "$moved" -eq 1 ]] && echo y || echo ies)"
    echo
    [[ -n "$backup" ]] && echo "  ℹ️   Kept the old copies that ~/.agents/skills already had in ${backup/#$HOME/\~}"
    return 0
}

# codex_duplicates lists the skills of ~/.codex/skills that ~/.agents/skills also has. Dot entries
# (Codex's .system) never count. Nothing is listed when ~/.codex/skills is a symlink.
codex_duplicates() {
    [[ -d "$CODEX_ROOT" && ! -L "$CODEX_ROOT" ]] || return 0
    local dir name
    for dir in "$CODEX_ROOT"/*/; do
        [[ -d "$dir" ]] || continue
        name="$(basename "$dir")"
        [[ -e "$AGENTS_ROOT/$name" ]] && printf '%s\n' "$name"
    done
    return 0
}

remove_codex_duplicates() {
    local name dropped=()
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        rm -rf "${CODEX_ROOT:?}/$name"
        dropped+=("$name")
    done < <(codex_duplicates)
    if [[ ${#dropped[@]} -gt 0 ]]; then
        echo "  ✅  Removed ${#dropped[@]} duplicate cop$([[ ${#dropped[@]} -eq 1 ]] && echo y || echo ies) from ~/.codex/skills (Codex reads ~/.agents/skills): ${dropped[*]}"
    fi
    return 0
}

# remove_skill_copy deletes one skill from a root, never through a symlinked root (that would
# delete the real copy in ~/.agents/skills).
remove_skill_copy() {
    local root="$1" name="$2"
    [[ -L "$root" ]] && return 0
    # A name is one folder of the root. One with "/" or ".." would name a folder outside it.
    if [[ -z "$name" || "$name" == */* || "$name" == .* ]]; then
        echo "  ❌  \"$name\" is not the name of a skill: nothing is removed." >&2
        return 1
    fi
    rm -rf "${root:?}/$name"
}

skill_scope() {
    extract_frontmatter_field "$1/SKILL.md" scope 2>/dev/null || true
}

is_repo_scoped() {
    [[ "$(skill_scope "$1")" == repo ]]
}

# skill_src prints the source directory of a bundled skill: the first of SKILLS_SRC_DIRS that has it.
skill_src() {
    local base
    for base in "${SKILLS_SRC_DIRS[@]}"; do
        [[ -f "$base/$1/SKILL.md" ]] && { printf '%s\n' "$base/$1"; return 0; }
    done
    return 1
}

# external_skills [name] prints "<name><TAB><repo>" for each skill of modules/ai-skills/data/external-skills.json,
# or only for <name>.
# An entry with "optional": true belongs to an opt-in bundle: without a name it is printed only
# once it is installed, so a default install or check leaves it alone until then. Pass "all" as
# the second argument to print it anyway (the list does).
external_skills() {
    [[ -f "$EXTERNAL_SKILLS_FILE" ]] || return 0
    local name repo optional
    while IFS=$'\t' read -r name repo optional; do
        [[ -n "$name" ]] || continue
        if [[ "$optional" == true && -z "${1:-}" && "${2:-}" != all && ! -f "$AGENTS_ROOT/$name/SKILL.md" ]]; then
            continue
        fi
        printf '%s\t%s\n' "$name" "$repo"
    done < <(jq -r --arg f "${1:-}" '.skills[]? | select($f == "" or .name == $f) | "\(.name)\t\(.repo)\t\(.optional // false)"' "$EXTERNAL_SKILLS_FILE")
}

# external_telemetry_off <name>: true when the entry sets "telemetry": false.
external_telemetry_off() {
    [[ "$(jq -r --arg n "$1" '.skills[]? | select(.name == $n) | if .telemetry == false then "off" else "on" end' "$EXTERNAL_SKILLS_FILE")" == off ]]
}

is_external() {
    [[ -n "$(external_skills "$1")" ]]
}

# install_external <name> <repo> installs one external skill into ~/.agents/skills only (the
# universal agent target): ~/.claude/skills sees it through its link. Returns 1 on a failure.
install_external() {
    local name="$1" repo="$2" log ver quiet=()
    if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
        printf "  ⏭️   %-22s skipped (RIGZ_SETUP_SKIP_INSTALLS=1); from %s\n" "$name" "$repo"
        return 0
    fi
    # On a new machine the Node.js of nvm was installed a moment ago, by the hook of tool-node,
    # and this process does not have it on PATH yet.
    if ! command -v npx &>/dev/null; then
        # shellcheck source=lib/common.sh
        source "$RIGZ_LIB/common.sh"
        ensure_brew_in_path
    fi
    if ! command -v npx &>/dev/null; then
        printf "  ⚠️   %-22s not installed: npx is missing (install Node.js, then run: rigz ai skills -i -s %s)\n" "$name" "$name"
        return 1
    fi
    log="$(mktemp)"
    # "telemetry": false in the entry: the skills CLI then sends no install report and no audit request.
    external_telemetry_off "$name" && quiet=(env DISABLE_TELEMETRY=1)
    # stdin is /dev/null: the skills CLI must never wait for an answer during setup.
    # ${quiet[@]+...}: bash 3.2 treats an empty array as unset under set -u.
    if ${quiet[@]+"${quiet[@]}"} npx -y skills add "$repo" --skill "$name" -g -y -a universal >"$log" 2>&1 </dev/null \
        && [[ -f "$AGENTS_ROOT/$name/SKILL.md" ]]; then
        ver="$(extract_frontmatter_field "$AGENTS_ROOT/$name/SKILL.md" "version")"
        printf "  ✅  %-22s v%-8s <- %s\n" "$name" "${ver:-0.0.0}" "$repo"
        rm -f "$log"
        return 0
    fi
    printf "  ⚠️   %-22s could not be installed from %s:\n" "$name" "$repo"
    tail -n 5 "$log" | sed 's/^/        /'
    rm -f "$log"
    return 1
}

# uninstall_external <name> removes one external skill with the skills CLI, which installed it:
# `skills remove` also drops its entry from ~/.agents/.skill-lock.json, so the CLI no longer lists
# or updates it. The copies are then deleted directly too, which is all that happens without npx
# (or with RIGZ_SETUP_SKIP_INSTALLS=1).
uninstall_external() {
    local name="$1" root quiet=()
    if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] && command -v npx &>/dev/null; then
        external_telemetry_off "$name" && quiet=(env DISABLE_TELEMETRY=1)
        # stdin is /dev/null: the skills CLI must never wait for an answer.
        ${quiet[@]+"${quiet[@]}"} npx -y skills remove "$name" -g -y >/dev/null 2>&1 </dev/null \
            || printf "  ⚠️   %-22s the skills CLI could not remove it; deleting the copies only\n" "$name"
    fi
    for root in "$AGENTS_ROOT" "$CLAUDE_ROOT" "$CODEX_ROOT" "${LEGACY_ROOTS[@]}"; do
        remove_skill_copy "$root" "$name"
    done
}

# installed_from <name>: the repository that the installed copy of a skill came from, in small
# letters, as the skills CLI recorded it in its lock file; nothing when it recorded none.
installed_from() {
    local lock="${AGENTS_ROOT%/skills}/.skill-lock.json"
    [[ -f "$lock" ]] || return 0
    jq -r --arg n "$1" '.skills[$n].source // empty | ascii_downcase | sub("\\.git$"; "")' "$lock" 2>/dev/null || true
}

# left_skills [kept] lists the external skills that left the list and are still installed, one
# name per line. A name that is in the list again, or that is a bundled skill now, has not left.
#
# A skill counts only when its installed copy came from the repository that the list named. A
# person can install another skill of the same name with npx skills add, and that one is theirs:
# with "kept" the function lists those instead, and the copies whose origin nobody recorded.
left_skills() {
    local want="${1:-}" name repo from
    while IFS=$'\t' read -r name repo; do
        [[ -n "$name" && -f "$AGENTS_ROOT/$name/SKILL.md" ]] || continue
        is_external "$name" && continue
        skill_src "$name" >/dev/null && continue
        from="$(installed_from "$name")"
        repo="$(printf '%s' "$repo" | tr '[:upper:]' '[:lower:]')"
        if [[ -n "$from" && "$from" == "$repo" ]]; then
            [[ "$want" == kept ]] || printf '%s\n' "$name"
        elif [[ "$want" == kept ]]; then
            printf '%s\n' "$name"
        fi
    done < <(rigz_list_left "$EXTERNAL_SKILLS_FILE" repo)
}

# discover_skills <filter> <mode> lists bundled skill names. Repo-scoped skills are never listed.
# Optional skills (metadata.scope: optional) are listed when named, for `list` and `uninstall`, and
# for `install`/`check` only once they are installed globally.
discover_skills() {
    local filter="${1:-}" mode="${2:-list}" dir base name
    if [[ -n "$filter" ]]; then
        if ! dir="$(skill_src "$filter")"; then
            # An external skill is handled by its own loop in each action.
            is_external "$filter" && return 0
            echo "❌ Unknown skill: $filter (not in skills/ or modules/ai-skills/data/external-skills.json)" >&2
            return 1
        fi
        if is_repo_scoped "$dir"; then
            echo "  ℹ️   $filter is repo-local (metadata.scope: repo); it is not installed globally" >&2
            return 0
        fi
        printf '%s\n' "$filter"
        return 0
    fi
    for base in "${SKILLS_SRC_DIRS[@]}"; do
        for dir in "$base"/*/; do
            [[ -f "$dir/SKILL.md" ]] || continue
            name="$(basename "$dir")"
            [[ "$(skill_src "$name")" == "${dir%/}" ]] || continue
            is_repo_scoped "$dir" && continue
            if [[ "$(skill_scope "$dir")" == optional && ( "$mode" == install || "$mode" == check ) ]]; then
                [[ -f "$AGENTS_ROOT/$name/SKILL.md" ]] || continue
            fi
            printf '%s\n' "$name"
        done
    done | sort
}

# Sync the host skills into the Docker Sandboxes shared store that the ai-sandbox kit links in.
# `sbx skills import` copies every global skill (~/.agents/skills first), and also imports folders
# that are not skills (e.g. Claude Code's ~/.claude/skills/synced); remove entries without a SKILL.md.
sync_sbx_skill_store() {
    [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] || return 0
    command -v sbx &>/dev/null || return 0
    if ! sbx skills import --force >/dev/null 2>&1; then
        echo "  ⚠️   Could not sync the sbx skill store (is the sbx daemon running? run: rigz sbx doctor)"
        return 0
    fi
    local store_json store name removed=0
    store_json="$(sbx skills ls --json 2>/dev/null || true)"
    store="$(printf '%s' "$store_json" | jq -r '.store // empty' 2>/dev/null || true)"
    if [[ -n "$store" ]]; then
        while IFS= read -r name; do
            [[ -n "$name" && ! -f "$store/$name/SKILL.md" ]] || continue
            sbx skills rm --force "$name" >/dev/null 2>&1 && removed=$((removed + 1))
        done < <(printf '%s' "$store_json" | jq -r '.skills[]?' 2>/dev/null)
    fi
    printf "  ✅  Synced sbx skill store for Docker Sandboxes%s\n" "$([[ "$removed" -gt 0 ]] && echo " (removed $removed non-skill entr$([[ "$removed" -eq 1 ]] && echo y || echo ies))")"
}

declare -a actions=()
skill_filter=""
add_repo="" assume_yes=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -l|--list)
            actions+=("list")
            shift
            ;;
        -i|--install)
            actions+=("install")
            shift
            ;;
        -c|--check)
            actions+=("check")
            shift
            ;;
        -u|--uninstall)
            actions+=("uninstall")
            shift
            ;;
        -p|--prune)
            actions+=("prune")
            shift
            ;;
        -y|--yes)
            assume_yes=1
            shift
            ;;
        -a|--add)
            actions+=("add")
            add_repo="${2:-}"
            if [[ -z "$add_repo" ]]; then
                echo "❌ --add requires a repository or skill identifier (e.g. obra/superpowers)" >&2
                exit 2
            fi
            shift 2
            ;;
        -s|--skill)
            skill_filter="${2:-}"
            if [[ -z "$skill_filter" ]]; then
                echo "❌ --skill requires a skill name" >&2
                exit 2
            fi
            shift 2
            ;;
        --help|-h)
            show_usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

if [[ "${#actions[@]}" -eq 0 ]]; then
    actions=("list")
fi

# An unknown -s name fails here: inside the actions it is read through a process substitution,
# whose exit status is lost.
if [[ -n "$skill_filter" && "${actions[*]}" != add && "${actions[*]}" != prune ]] && ! skill_src "$skill_filter" >/dev/null && ! is_external "$skill_filter"; then
    echo "❌ Unknown skill: $skill_filter (not in skills/ or modules/ai-skills/data/external-skills.json)" >&2
    exit 1
fi

for action in "${actions[@]}"; do
case "$action" in
    list)
        if [[ -z "$skill_filter" ]] || skill_src "$skill_filter" >/dev/null; then
        echo "==> Bundled workstation skills (skills/):"
        printf "  %-22s %-9s %-7s %-10s %-10s %-10s\n" "SKILL" "VERSION" "LINES" ".agents" "claude" "codex"
        printf "  %-22s %-9s %-7s %-10s %-10s %-10s\n" "-----" "-------" "-----" "-------" "------" "-----"
        while IFS= read -r skill; do
            [[ -n "$skill" ]] || continue
            skill_md="$(skill_src "$skill")/SKILL.md"
            ver="$(extract_frontmatter_field "$skill_md" "version")"
            [[ -n "$ver" ]] || ver="-"
            lines="$(wc -l < "$skill_md" | tr -d ' ')"
            statuses=()
            target_md="$AGENTS_ROOT/$skill/SKILL.md"
            if [[ -f "$target_md" ]]; then
                tver="$(extract_frontmatter_field "$target_md" "version")"
                if [[ "$tver" == "$ver" ]]; then statuses+=("ok"); else statuses+=("drift:$tver"); fi
            else
                statuses+=("missing")
            fi
            if [[ "$(claude_link_state)" == ok ]]; then statuses+=("link"); else statuses+=("no-link"); fi
            if [[ -d "$CODEX_ROOT/$skill" && ! -L "$CODEX_ROOT" ]]; then statuses+=("duplicate"); else statuses+=("-"); fi
            printf "  %-22s %-9s %-7s %-10s %-10s %-10s\n" \
                "$skill" "$ver" "$lines" "${statuses[0]}" "${statuses[1]}" "${statuses[2]}"
        done < <(discover_skills "$skill_filter" list)
        fi
        if [[ -n "$(external_skills "$skill_filter" all)" ]]; then
            echo "==> External skills (modules/ai-skills/data/external-skills.json):"
            printf "  %-22s %-9s %-10s %s\n" "SKILL" "VERSION" ".agents" "SOURCE"
            printf "  %-22s %-9s %-10s %s\n" "-----" "-------" "-------" "------"
            while IFS=$'\t' read -r name repo; do
                [[ -n "$name" ]] || continue
                target_md="$AGENTS_ROOT/$name/SKILL.md"
                if [[ -f "$target_md" ]]; then
                    tver="$(extract_frontmatter_field "$target_md" "version")"; state=ok
                else
                    tver="-"; state=missing
                fi
                printf "  %-22s %-9s %-10s %s\n" "$name" "${tver:--}" "$state" "$repo"
            done < <(external_skills "$skill_filter" all)
        fi
        ;;

    install)
        echo "==> Installing bundled skills for Claude Code, OpenAI Codex, Antigravity, and Copilot..."
        count=0
        while IFS= read -r skill; do
            [[ -n "$skill" ]] || continue
            src="$(skill_src "$skill")"
            ver="$(extract_frontmatter_field "$src/SKILL.md" "version")"
            dest="$AGENTS_ROOT/$skill"
            rm -rf "$dest"
            mkdir -p "$AGENTS_ROOT"
            cp -R "$src" "$dest"
            if [[ -d "$dest/scripts" ]]; then
                chmod +x "$dest/scripts/"*.sh 2>/dev/null || true
            fi
            for root in "${LEGACY_ROOTS[@]}"; do
                rm -rf "${root:?}/$skill"
            done
            printf "  ✅  %-22s v%-8s -> ~/.agents/skills\n" "$skill" "${ver:-0.0.0}"
            # The skill of the old tool and rigz-cli are never installed together: an agent
            # with both would run the commands of a tool that is gone.
            if [[ "$skill" == rigz-cli && -f "$AGENTS_ROOT/tz-cli/SKILL.md" ]]; then
                rm -rf "${AGENTS_ROOT:?}/tz-cli"
                for root in "${LEGACY_ROOTS[@]}"; do
                    remove_skill_copy "$root" tz-cli
                done
                printf "  ✅  %-22s removed: rigz-cli takes its place\n" "tz-cli"
            fi
            count=$((count + 1))
        done < <(discover_skills "$skill_filter" install)
        echo "  ℹ️  Installed $count skill(s) into ~/.agents/skills."
        ensure_claude_link
        # External skills come after the link, so the skills CLI finds ~/.claude/skills already
        # pointing at ~/.agents/skills and writes one real copy there.
        if [[ -n "$(external_skills "$skill_filter")" ]]; then
            echo "==> Installing external skills (modules/ai-skills/data/external-skills.json)..."
            ext_failed=0
            while IFS=$'\t' read -r name repo; do
                [[ -n "$name" ]] || continue
                install_external "$name" "$repo" || ext_failed=$((ext_failed + 1))
            done < <(external_skills "$skill_filter")
            [[ "$ext_failed" -eq 0 ]] || echo "  ⚠️   $ext_failed external skill(s) not installed; the bundled skills are in place"
        fi
        remove_codex_duplicates
        sync_sbx_skill_store
        ;;

    check)
        echo "==> Checking bundled skills and global agent installations..."
        errors=0
        warnings=0
        # The skill of the CLI comes with rigz. Without it an agent has no guide to rigz, and the
        # loop below would not name it: it lists only what it finds.
        if [[ -z "$skill_filter" && ! -f "$ROOT/skills/rigz-cli/SKILL.md" ]]; then
            echo "  ❌  rigz-cli: this rigz does not carry the skill of the CLI ($ROOT/skills/rigz-cli)"
            errors=$((errors + 1))
        fi
        while IFS= read -r skill; do
            [[ -n "$skill" ]] || continue
            skill_md="$(skill_src "$skill")/SKILL.md"
            if [[ ! -f "$skill_md" ]]; then
                echo "  ❌  $skill: missing SKILL.md"
                errors=$((errors + 1))
                continue
            fi
            fm_name="$(extract_frontmatter_field "$skill_md" "name")"
            fm_ver="$(extract_frontmatter_field "$skill_md" "version")"
            lines="$(wc -l < "$skill_md" | tr -d ' ')"

            if [[ "$fm_name" != "$skill" ]]; then
                echo "  ❌  $skill: frontmatter name '$fm_name' does not match directory '$skill'"
                errors=$((errors + 1))
            fi
            if [[ -z "$fm_ver" ]]; then
                echo "  ⚠️  $skill: missing metadata.version in SKILL.md"
                warnings=$((warnings + 1))
            fi
            if [[ "$lines" -gt 500 ]]; then
                echo "  ⚠️  $skill: SKILL.md is $lines lines (> 500 line budget)"
                warnings=$((warnings + 1))
            fi

            target_md="$AGENTS_ROOT/$skill/SKILL.md"
            if [[ ! -f "$target_md" ]]; then
                echo "  ⚠️  $skill: not installed in ~/.agents/skills (run: rigz ai skills -i -s $skill)"
                warnings=$((warnings + 1))
            elif ! cmp -s "$skill_md" "$target_md"; then
                echo "  ⚠️  $skill: global copy drifted in ~/.agents/skills (run: rigz ai skills -i -s $skill)"
                warnings=$((warnings + 1))
            else
                printf "  ✅  %-22s v%-8s (%s lines, installed in ~/.agents/skills)\n" "$skill" "${fm_ver:-0.0.0}" "$lines"
            fi
        done < <(discover_skills "$skill_filter" check)

        while IFS=$'\t' read -r name repo; do
            [[ -n "$name" ]] || continue
            if skill_src "$name" >/dev/null; then
                echo "  ❌  $name: listed in modules/ai-skills/data/external-skills.json and also bundled in skills/; keep one source"
                errors=$((errors + 1))
            elif [[ -f "$AGENTS_ROOT/$name/SKILL.md" ]]; then
                ver="$(extract_frontmatter_field "$AGENTS_ROOT/$name/SKILL.md" "version")"
                printf "  ✅  %-22s v%-8s (external, from %s, installed in ~/.agents/skills)\n" "$name" "${ver:-0.0.0}" "$repo"
            else
                echo "  ⚠️  $name: external skill from $repo is not installed (run: rigz ai skills -i -s $name)"
                warnings=$((warnings + 1))
            fi
        done < <(external_skills "$skill_filter")

        link_state="$(claude_link_state)"
        case "$link_state" in
            ok) echo "  ✅  ~/.claude/skills -> ~/.agents/skills (Claude Code sees the same skills)" ;;
            missing) echo "  ⚠️  ~/.claude/skills is missing, so Claude Code sees no global skill (run: rigz setup or rigz doctor -f)"; warnings=$((warnings + 1)) ;;
            dir|file) echo "  ⚠️  ~/.claude/skills is a separate copy, not a link to ~/.agents/skills, so it drifts (run: rigz setup or rigz doctor -f)"; warnings=$((warnings + 1)) ;;
            other:*) echo "  ⚠️  ~/.claude/skills links to ${link_state#other:}, not ~/.agents/skills (run: rigz setup or rigz doctor -f)"; warnings=$((warnings + 1)) ;;
        esac
        if [[ -L "$CODEX_ROOT" ]]; then
            echo "  ⚠️  ~/.codex/skills is a symlink: Codex reads ~/.agents/skills already, so it loads every skill twice. Make it a directory that holds only Codex's .system."
            warnings=$((warnings + 1))
        else
            mapfile -t dups < <(codex_duplicates)
            if [[ ${#dups[@]} -gt 0 ]]; then
                echo "  ⚠️  Codex loads ${#dups[@]} skill(s) twice: ~/.codex/skills duplicates ~/.agents/skills for ${dups[*]} (run: rigz doctor -f)"
                warnings=$((warnings + 1))
            fi
        fi

        # A note, not a fault: the person decides whether a skill that left the list goes.
        mapfile -t gone < <(left_skills)
        if [[ ${#gone[@]} -gt 0 ]]; then
            echo "  ℹ️   ${#gone[@]} skill(s) left the list and are still installed: ${gone[*]} (remove: rigz ai skills -p)"
        fi

        if [[ "$errors" -gt 0 ]]; then
            echo "❌ Skill check failed with $errors error(s) and $warnings warning(s)." >&2
            exit 1
        fi
        ;;

    prune)
        echo "==> External skills that left the list..."
        mapfile -t gone < <(left_skills)
        mapfile -t kept < <(left_skills kept)
        if [[ ${#kept[@]} -gt 0 ]]; then
            echo "  ℹ️   Left alone, not installed from the repository of the list: ${kept[*]} (remove one yourself: npx skills remove <name> -g)"
        fi
        if [[ ${#gone[@]} -eq 0 ]]; then
            echo "  ✅  Nothing to remove: no skill that left the list is installed from it"
            continue
        fi
        printf "  %s\n" "${gone[@]}"
        rc=0
        rigz_left_confirm "$assume_yes" "Remove these ${#gone[@]} skill(s) from ~/.agents/skills?" || rc=$?
        if [[ "$rc" -eq 3 ]]; then
            exit 3
        elif [[ "$rc" -ne 0 ]]; then
            echo "  Nothing was removed."
            continue
        fi
        for name in "${gone[@]}"; do
            # The skills CLI drops its lock entry too; without it the copies are deleted directly.
            if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] && command -v npx &>/dev/null; then
                npx -y skills remove "$name" -g -y >/dev/null 2>&1 </dev/null || true
            fi
            for root in "$AGENTS_ROOT" "$CLAUDE_ROOT" "$CODEX_ROOT" "${LEGACY_ROOTS[@]}"; do
                remove_skill_copy "$root" "$name"
            done
            printf "  🗑️   Removed %s\n" "$name"
        done
        ;;

    uninstall)
        echo "==> Removing bundled skills from global agent directories..."
        while IFS= read -r skill; do
            [[ -n "$skill" ]] || continue
            for root in "$AGENTS_ROOT" "$CLAUDE_ROOT" "$CODEX_ROOT" "${LEGACY_ROOTS[@]}"; do
                remove_skill_copy "$root" "$skill"
            done
            printf "  🗑️   Removed %s from ~/.agents/skills (and any old copy in ~/.claude or ~/.codex)\n" "$skill"
        done < <(discover_skills "$skill_filter" uninstall)
        while IFS=$'\t' read -r name repo; do
            [[ -n "$name" ]] || continue
            uninstall_external "$name"
            printf "  🗑️   Removed %s (external, from %s) from ~/.agents/skills\n" "$name" "$repo"
        done < <(external_skills "$skill_filter")
        ;;

    add)
        if ! command -v npx &>/dev/null; then
            echo "❌ npx is required to install community skills from skills.sh" >&2
            exit 1
        fi
        echo "==> Installing community skill from $add_repo..."
        npx_args=(-y skills add "$add_repo" -g)
        if [[ -n "$skill_filter" ]]; then
            npx_args+=(-s "$skill_filter")
        fi
        npx "${npx_args[@]}"
        ensure_claude_link
        remove_codex_duplicates
        echo "  ✅  Installed into ~/.agents/skills (Claude Code through the ~/.claude/skills link; Codex reads it directly)"
        ;;
esac
done
