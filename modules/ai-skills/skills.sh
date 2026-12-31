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
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
EXTERNAL_SKILLS_FILE="${RIGZ_EXTERNAL_SKILLS_FILE:-$(rigz_list "$ROOT/modules/ai-skills/data/external-skills.json")}"

# One real copy: ~/.agents/skills (read by Antigravity, Copilot and Codex). Claude Code reads only
# ~/.claude/skills, so that is a symlink to it. ~/.codex/skills holds only Codex's own .system
# skills: Codex 0.171+ also reads ~/.agents/skills, so a copy there makes it load the skill twice.
AGENTS_ROOT="$HOME/.agents/skills"
CLAUDE_ROOT="$HOME/.claude/skills"
CODEX_ROOT="$HOME/.codex/skills"
# The lock file of the skills CLI: the repository that each installed skill came from.
SKILL_LOCK_FILE="${AGENTS_ROOT%/skills}/.skill-lock.json"
# What each repository had at the last install, for the entries of the list that stand for a
# whole repository: {"<repo>": ["<skill>", ...]}. It is beside the lock file, and rigz writes it.
REPO_SKILLS_FILE="${AGENTS_ROOT%/skills}/.rigz-skill-repos.json"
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
  -i, --install       Install/sync bundled skills and the external ones of modules/ai-skills/data/external-skills.json into ~/.agents/skills, link ~/.claude/skills, and sync the sbx skill store.
                      An entry of the list without a name stands for every skill of its repository:
                      the repository is asked what it has, so a new skill of it installs here
  -c, --check         Validate SKILL.md structure, line counts, global drift, the ~/.claude/skills link, and Codex duplicates
  -u, --uninstall     Remove bundled and external skills from global agent directories
  -p, --prune         Remove the external skills that left the list (of rigz or of an overlay) and are
                      still installed, after a question. A skill of a whole repository has left when
                      the repository no longer has it, or when "except" of its entry names it
  -y, --yes           With -p: remove without the question
  -a, --add <repo>    Install a community skill globally via npx skills add
  -s, --skill <skill> Scope install, check, or uninstall to a single skill name (bundled or external)

Skills whose SKILL.md sets `metadata.scope: repo` stay in the repo and are never installed globally.
Skills with `metadata.scope: optional`, and external skills with "optional": true (e.g.
camoufox-assistant), install only by name (-s) or through their bundle (rigz ai mcp -i); once
installed they are checked and updated like the others.
External skills (modules/ai-skills/data/external-skills.json) live in other repositories and are installed with
`npx skills add <repo> --skill <name> -g -y -a universal`, so they need Node.js and the network.
An entry with a name is one skill. An entry without a name is every skill of its repository,
as `npx skills add <repo> --list` names them, but those in "except" of the entry. An entry with
a name comes first: it gives its skill the fields of its own, such as "optional".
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

# json_file <file> prints the file when it holds a JSON object, and /dev/null when it does not:
# a file that rigz did not write, or that is broken, must not stop the list from being read.
json_file() {
    if [[ -f "$1" ]] && jq -e 'type == "object"' "$1" >/dev/null 2>&1; then
        printf '%s\n' "$1"
    else
        printf '/dev/null\n'
    fi
}

# The jq functions that the readers of the list share. A name from a repository or from the lock
# file becomes a folder of ~/.agents/skills, so only one plain name counts.
# shellcheck disable=SC2016  # jq code, not shell
JQ_SKILL_DEFS='
    def plain: type == "string" and test("^[A-Za-z0-9@][A-Za-z0-9@._+-]*$") and (contains("..") | not);
    def low: ascii_downcase | sub("\\.git$"; "");
    def whole: select((.name // "") == "" and ((.repo // "") | type == "string" and . != ""));
    def except_of: .except | if type == "array" then map(select(type == "string")) else [] end;
'

# external_skills [name] prints "<name><TAB><repo>" for each skill of modules/ai-skills/data/external-skills.json,
# or only for <name>.
# An entry with "optional": true belongs to an opt-in bundle: without a name it is printed only
# once it is installed, so a default install or check leaves it alone until then. Pass "all" as
# the second argument to print it anyway (the list does).
#
# An entry without a name stands for every skill of its repository but those in its "except".
# What the repository has comes from the last install (REPO_SKILLS_FILE); before the first one it
# is what is installed from the repository, as the lock file of the skills CLI says. The entries
# with a name are printed first, and a skill that has one is not printed again: its own entry
# decides about it. Of two whole repositories with a skill of the same name the first has it, and
# a bundled skill of that name is left to rigz.
external_skills() {
    [[ -f "$EXTERNAL_SKILLS_FILE" ]] || return 0
    local name repo optional kind
    # shellcheck disable=SC2016  # jq code, not shell
    while IFS=$'\t' read -r name repo optional kind; do
        [[ -n "$name" ]] || continue
        if [[ "$optional" == true && -z "${1:-}" && "${2:-}" != all && ! -f "$AGENTS_ROOT/$name/SKILL.md" ]]; then
            continue
        fi
        if [[ "$kind" != name ]]; then
            skill_src "$name" >/dev/null && continue
            [[ "$kind" == lock && ! -f "$AGENTS_ROOT/$name/SKILL.md" ]] && continue
        fi
        printf '%s\t%s\n' "$name" "$repo"
    done < <(jq -r --arg f "${1:-}" --slurpfile cache "$(json_file "$REPO_SKILLS_FILE")" --slurpfile lock "$(json_file "$SKILL_LOCK_FILE")" "$JQ_SKILL_DEFS"'
        ($cache[0] // {}) as $c
        | ($lock[0].skills // {} | if type == "object" then . else {} end) as $l
        | [.skills[]? | select((.name // "") != "")] as $named
        | ($named[] | [.name, .repo, ((.optional // false) | tostring), "name"]),
          (reduce (.skills[]? | whole) as $e ({seen: ($named | map(.name)), out: []};
              $e.repo as $r
              | ($e | except_of) as $x
              | (if ($c[$r] | type) == "array" then {kind: "repo", has: $c[$r]}
                 else {kind: "lock", has: [$l | to_entries[] | select(((.value.source? // "") | tostring | low) == ($r | low)) | .key]} end) as $h
              | reduce ($h.has[] | select(plain)) as $n (.;
                  if any($x[]; . == $n) or any(.seen[]; . == $n) then .
                  else .seen += [$n] | .out += [[$n, $r, "false", $h.kind]] end))
           | .out[])
        | select($f == "" or .[0] == $f) | @tsv' "$EXTERNAL_SKILLS_FILE" 2>/dev/null || true)
}

# repo_entries prints the repository of each entry that stands for a whole repository.
repo_entries() {
    [[ -f "$EXTERNAL_SKILLS_FILE" ]] || return 0
    jq -r "$JQ_SKILL_DEFS"'.skills[]? | whole | .repo' "$EXTERNAL_SKILLS_FILE" 2>/dev/null || true
}

# external_telemetry_off <name> [repo]: true when the entry sets "telemetry": false. The entry of
# a skill is the one with its name, or without one the entry of its whole repository.
external_telemetry_off() {
    [[ "$(jq -r --arg n "$1" --arg r "${2:-}" "$JQ_SKILL_DEFS"'
        ([.skills[]? | select(.name == $n)][0] // [.skills[]? | whole | select(.repo == $r)][0] // {})
        | if .telemetry == false then "off" else "on" end' "$EXTERNAL_SKILLS_FILE" 2>/dev/null)" == off ]]
}

# npx_of_this_system: true when the npx on PATH is a program of this system. In WSL2 the PATH
# ends with the folders of Windows, so the npx of a Node.js for Windows can be the one that is
# found. It starts node.exe, and the skills CLI then writes into the home folder of Windows, not
# into this one. Such an npx is on a Windows drive, or has node.exe beside it.
npx_of_this_system() {
    local npx
    npx="$(command -v npx 2>/dev/null)" || return 1
    platform_has_windows_host || return 0
    [[ "$npx" != /mnt/[a-z]/* && ! -e "${npx%/*}/node.exe" ]]
}

# ensure_npx: true when an npx of this system is there. On a new machine the Node.js of nvm was
# installed a moment ago, by the hook of tool-node, and this process does not have it on PATH
# yet. Its folder goes to the front of PATH, so it is found before an npx of the Windows host.
ensure_npx() {
    if ! npx_of_this_system; then
        ensure_brew_in_path
    fi
    npx_of_this_system
}

# list_repo <repo> prints the names of the skills that a repository has now, one per line, as the
# skills CLI lists them: a skill that its author hides from the list (metadata.internal) is not in
# it, and installs only through an entry with its name. The CLI has no other output than the one
# for people, in which a name is a line of its own after four spaces. Returns 1 when the CLI fails.
list_repo() {
    local repo="$1" log rc=0 quiet=()
    log="$(mktemp)"
    external_telemetry_off "" "$repo" && quiet=(env DISABLE_TELEMETRY=1)
    # stdin is /dev/null: the skills CLI must never wait for an answer during setup.
    ${quiet[@]+"${quiet[@]}"} npx -y skills add "$repo" --list >"$log" 2>&1 </dev/null || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        LC_ALL=C sed $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' "$log" | LC_ALL=C tr -d '\r' \
            | LC_ALL=C sed -n -E 's/^[^ A-Za-z0-9]+ {4}([A-Za-z0-9@][A-Za-z0-9@._+-]*)[[:space:]]*$/\1/p' \
            | { grep -v -F '..' || true; }
    fi
    rm -f "$log"
    return "$rc"
}

# refresh_repo_lists asks each whole repository of the list what it has, and records the answer
# in REPO_SKILLS_FILE. A repository that does not answer keeps its last answer, with a line that
# says so: the skills that are installed from it are still updated, and a new one waits.
refresh_repo_lists() {
    [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] || return 0
    [[ -n "$(repo_entries)" ]] || return 0
    ensure_npx || return 0
    local repo names old json='{}'
    old="$(json_file "$REPO_SKILLS_FILE")"
    while IFS= read -r repo; do
        [[ -n "$repo" ]] || continue
        names="$(list_repo "$repo")" || names=""
        if [[ -n "$names" ]]; then
            json="$(jq -c --arg r "$repo" --arg n "$names" '.[$r] = ($n | split("\n") | map(select(. != "")))' <<<"$json")"
        else
            echo "  ⚠️   $repo: the skills CLI did not list the skills of the repository; a new skill of it is not installed this time"
            json="$(jq -c --arg r "$repo" --slurpfile old "$old" 'if ($old[0][$r]? | type) == "array" then .[$r] = $old[0][$r] else . end' <<<"$json")"
        fi
    done < <(repo_entries)
    mkdir -p "${REPO_SKILLS_FILE%/*}"
    printf '%s\n' "$json" > "$REPO_SKILLS_FILE.new" && mv "$REPO_SKILLS_FILE.new" "$REPO_SKILLS_FILE"
}

# installed_of_repo <repo> prints the installed skills that came from a repository, as the skills
# CLI recorded it in its lock file.
installed_of_repo() {
    local name
    while IFS= read -r name; do
        [[ -n "$name" && -f "$AGENTS_ROOT/$name/SKILL.md" ]] && printf '%s\n' "$name"
    done < <(jq -r --arg r "$1" "$JQ_SKILL_DEFS"'
        (.skills // {}) | to_entries[] | select(((.value.source? // "") | tostring | low) == ($r | low)) | .key | select(plain)' \
        "$(json_file "$SKILL_LOCK_FILE")" 2>/dev/null || true)
    return 0
}

# list_faults prints "<error|warning><TAB><text>" for each fault of the entries of the list that
# the merge of an overlay does not see: it knows a key and the fields that must be there, not
# what a whole repository means.
list_faults() {
    [[ -f "$EXTERNAL_SKILLS_FILE" ]] || return 0
    local repo
    jq -r --slurpfile cache "$(json_file "$REPO_SKILLS_FILE")" "$JQ_SKILL_DEFS"'
        ($cache[0] // {}) as $c
        | (.skills[]? | select((.name // "") != "" and has("except"))
            | "error\t\(.name): \"except\" is for an entry without a name, which stands for a whole repository"),
          (.skills[]? | whole
            | (select(has("except") and ((.except | type) != "array" or any(.except[]; type != "string")))
                | "error\t\(.repo): \"except\" must be a list of the names of skills"),
              (select(.optional == true)
                | "error\t\(.repo): \"optional\" is for an entry with a name; add one for the skill that is to wait"),
              (. as $e | select(($c[$e.repo] | type) == "array") | ($e | except_of)[]
                | select(. as $n | any($c[$e.repo][]; . == $n) | not)
                | "warning\t\($e.repo): \"except\" names \(.), which the repository does not have")),
          ([.skills[]? | whole | . as $e | (($c[$e.repo] | if type == "array" then . else [] end) - ($e | except_of))[] | {n: ., r: $e.repo}]
            | group_by(.n)[] | select(length > 1)
            | "warning\t\(.[0].n): \(map(.r) | join(" and ")) both have it, and the first of them in the list installs it")
    ' "$EXTERNAL_SKILLS_FILE" 2>/dev/null || true
    while IFS= read -r repo; do
        [[ -n "$repo" ]] || continue
        printf '%s\t%s: no skill of the repository is installed (run: rigz ai skills -i)\n' "$(missing_level)" "$repo"
    done < <(empty_repos)
    return 0
}

# empty_repos prints each whole repository of the list of which nothing is known and nothing is
# installed: it was never asked what it has, or it did not answer.
empty_repos() {
    local repo
    while IFS= read -r repo; do
        [[ -n "$repo" ]] || continue
        jq -e --arg r "$repo" '(.[$r] | type) == "array"' "$(json_file "$REPO_SKILLS_FILE")" >/dev/null 2>&1 && continue
        [[ -n "$(installed_of_repo "$repo")" ]] && continue
        printf '%s\n' "$repo"
    done < <(repo_entries)
    return 0
}

# missing_level prints what an external skill that is not installed is for the check: an error,
# which rigz setup repairs, or a warning on a machine that installs nothing from the network
# (RIGZ_SETUP_SKIP_INSTALLS=1), where the install left it out on purpose.
missing_level() {
    if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then echo warning; else echo error; fi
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
    if ! ensure_npx; then
        printf "  ⚠️   %-22s not installed: npx is missing (install Node.js, then run: rigz ai skills -i -s %s)\n" "$name" "$name"
        return 1
    fi
    log="$(mktemp)"
    # "telemetry": false in the entry: the skills CLI then sends no install report and no audit request.
    external_telemetry_off "$name" "$repo" && quiet=(env DISABLE_TELEMETRY=1)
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

# uninstall_external <name> [repo] removes one external skill with the skills CLI, which installed it:
# `skills remove` also drops its entry from ~/.agents/.skill-lock.json, so the CLI no longer lists
# or updates it. The copies are then deleted directly too, which is all that happens without npx
# (or with RIGZ_SETUP_SKIP_INSTALLS=1).
uninstall_external() {
    local name="$1" root quiet=()
    if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] && ensure_npx; then
        external_telemetry_off "$name" "${2:-}" && quiet=(env DISABLE_TELEMETRY=1)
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
    [[ -f "$SKILL_LOCK_FILE" ]] || return 0
    jq -r --arg n "$1" '.skills[$n].source // empty | ascii_downcase | sub("\\.git$"; "")' "$SKILL_LOCK_FILE" 2>/dev/null || true
}

# left_skills [kept] lists the external skills that left the list and are still installed, one
# name per line. A name that is in the list again, or that is a bundled skill now, has not left.
#
# A skill counts only when its installed copy came from the repository that the list named. A
# person can install another skill of the same name with npx skills add, and that one is theirs:
# with "kept" the function lists those instead, and the copies whose origin nobody recorded.
#
# A skill of a whole repository has left when it is installed from the repository and no entry
# stands for it any more: the entry of the repository left the list, the repository no longer
# has the skill, or "except" of the entry names it.
left_skills() {
    local want="${1:-}" name repo from skill
    {
        while IFS=$'\t' read -r name repo; do
            [[ -n "$name" ]] || continue
            if [[ "$name" == */* ]]; then
                # The key of an entry for a whole repository is the repository.
                [[ "$want" == kept ]] && continue
                while IFS= read -r skill; do
                    is_external "$skill" && continue
                    skill_src "$skill" >/dev/null && continue
                    printf '%s\n' "$skill"
                done < <(installed_of_repo "$repo")
                continue
            fi
            [[ -f "$AGENTS_ROOT/$name/SKILL.md" ]] || continue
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
        if [[ "$want" != kept ]]; then
            while IFS= read -r repo; do
                [[ -n "$repo" ]] || continue
                while IFS= read -r skill; do
                    is_external "$skill" && continue
                    skill_src "$skill" >/dev/null && continue
                    printf '%s\n' "$skill"
                done < <(installed_of_repo "$repo")
            done < <(repo_entries)
        fi
        true
    } | awk '!seen[$0]++'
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

# An install asks each whole repository what it has now, before anything reads the list: a skill
# that is new in a repository is then known. With -s only a name that nothing knows yet needs the
# answer of a repository: it can be a skill that is new there.
if [[ " ${actions[*]} " == *" install "* ]]; then
    if [[ -z "$skill_filter" ]] || { ! skill_src "$skill_filter" >/dev/null && ! is_external "$skill_filter"; }; then
        refresh_repo_lists
    fi
fi

# An unknown -s name fails here: inside the actions it is read through a process substitution,
# whose exit status is lost.
if [[ -n "$skill_filter" && "${actions[*]}" != add && "${actions[*]}" != prune ]] && ! skill_src "$skill_filter" >/dev/null && ! is_external "$skill_filter"; then
    echo "❌ Unknown skill: $skill_filter (not in skills/ or modules/ai-skills/data/external-skills.json)" >&2
    exit 1
fi

install_failed=0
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
        if [[ -z "$skill_filter" && -n "$(repo_entries)" ]]; then
            echo "==> Whole repositories: every skill of each, but those in \"except\":"
            while IFS= read -r repo; do
                [[ -n "$repo" ]] || continue
                count="$(external_skills "" all | awk -F'\t' -v r="$repo" '$2 == r' | wc -l | tr -d ' ')"
                except="$(jq -r --arg r "$repo" "$JQ_SKILL_DEFS"'[.skills[]? | whole | select(.repo == $r)][0] | except_of | join(" ")' "$EXTERNAL_SKILLS_FILE" 2>/dev/null || true)"
                printf "  %-32s %s skill(s)%s\n" "$repo" "$count" "$([[ -n "$except" ]] && echo "   except: $except")"
            done < <(repo_entries)
            while IFS=$'\t' read -r level text; do
                [[ -n "$text" ]] || continue
                if [[ "$level" == error ]]; then echo "  ❌  $text"; else echo "  ⚠️   $text"; fi
            done < <(list_faults)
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
        ext_failed=0
        if [[ -n "$(external_skills "$skill_filter")" ]]; then
            echo "==> Installing external skills (modules/ai-skills/data/external-skills.json)..."
            while IFS=$'\t' read -r name repo; do
                [[ -n "$name" ]] || continue
                install_external "$name" "$repo" || ext_failed=$((ext_failed + 1))
            done < <(external_skills "$skill_filter")
            [[ "$ext_failed" -eq 0 ]] || echo "  ⚠️   $ext_failed external skill(s) not installed; the bundled skills are in place"
        fi
        # A whole repository that did not say what it has: none of its skills was installed.
        if [[ -z "$skill_filter" && "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]]; then
            while IFS= read -r repo; do
                [[ -n "$repo" ]] || continue
                if ensure_npx; then
                    echo "  ⚠️   $repo: no skill of the repository is installed (run: rigz ai skills -i)"
                else
                    echo "  ⚠️   $repo: no skill of the repository is installed: npx is missing (install Node.js, then run: rigz ai skills -i)"
                fi
                ext_failed=$((ext_failed + 1))
            done < <(empty_repos)
        fi
        # The rest of the install still runs; the command then ends with 1, so that rigz setup
        # reports what rigz doctor will find.
        [[ "$ext_failed" -eq 0 ]] || install_failed=1
        if [[ -z "$skill_filter" && "${RIGZ_SETUP_SKIP_INSTALLS:-0}" == "1" ]]; then
            while IFS= read -r repo; do
                [[ -n "$repo" ]] || continue
                printf "  ⏭️   %-22s not asked for new skills (RIGZ_SETUP_SKIP_INSTALLS=1)\n" "$repo"
            done < <(repo_entries)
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
            elif [[ "$(missing_level)" == error ]]; then
                echo "  ❌  $name: external skill from $repo is not installed (run: rigz ai skills -i -s $name)"
                errors=$((errors + 1))
            else
                echo "  ⚠️  $name: external skill from $repo is not installed (run: rigz ai skills -i -s $name)"
                warnings=$((warnings + 1))
            fi
        done < <(external_skills "$skill_filter")

        if [[ -z "$skill_filter" ]]; then
            while IFS=$'\t' read -r level text; do
                [[ -n "$text" ]] || continue
                if [[ "$level" == error ]]; then
                    echo "  ❌  $text"
                    errors=$((errors + 1))
                else
                    echo "  ⚠️  $text"
                    warnings=$((warnings + 1))
                fi
            done < <(list_faults)
        fi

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
            if [[ "${RIGZ_SETUP_SKIP_INSTALLS:-0}" != "1" ]] && ensure_npx; then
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
            uninstall_external "$name" "$repo"
            printf "  🗑️   Removed %s (external, from %s) from ~/.agents/skills\n" "$name" "$repo"
        done < <(external_skills "$skill_filter")
        ;;

    add)
        if ! ensure_npx; then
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
[[ "$install_failed" -eq 0 ]] || exit 1
