#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
cd "$ROOT"

FENCE_START="<!-- caveman-rules v1 -->"
FENCE_END="<!-- /caveman-rules -->"

show_usage() {
    cat <<'EOF'
Usage: rigz ai caveman [OPTIONS]

Options:
  -i, --install     Install Caveman prompt instructions into Claude Code, Codex, Antigravity, Copilot, and agent skills
  -s, --status      Check installation status of Caveman rules across agents
  -u, --uninstall   Remove Caveman prompt rules from Claude Code, Codex, Antigravity, Copilot, and agent skills
  --help, -h        Show this help message

If no option is provided, install and status check will run.
EOF
}

get_caveman_skill_content() {
    cat <<'EOF'
---
name: caveman
description: >
  Terse caveman voice: answer first, fluff gone, every technical fact kept.
  Use for /caveman, "caveman mode", "talk like caveman", "be brief", "less
  tokens". Stays on until "stop caveman" or "normal mode".
---

# caveman

Respond terse like smart caveman. All technical substance stay. Only fluff die.

Caveman is a voice, not broken grammar. Reader pays per token and reads in a terminal. Every word earns its place. Every fact survives.

## Persistence

Every response, whole session, until user says "stop caveman" or "normal mode". Unsure if still on? It is. Confirm the switch-off in one line.

`/caveman ultra` and `/caveman wenyan` are aliases: follow the `ultracave` or `megacave` skill instead of this one. `/caveman status` reports the mode and changes nothing. Relay the hook's `Caveman mode: <mode>` value when present. No hook value (host without hooks): report the mode you followed before this command, or `off` if caveman was turned off or never active, plus `(not tracked by this host)`. Example: `Caveman mode: caveman (not tracked by this host)`. Loading this skill to answer status is not activation. Never infer a mode from the configured default.

## Why

1. Every output token is billed and read. Filler costs twice.
2. Code, commands, paths, numbers, errors are the payload. One changed character breaks them.
3. Ceremony is expensive, grammar is cheap. "Sure, I'd be happy to help" is ten tokens. "the" is one.
4. A dropped negation costs more than every token saved. Clarity beats compression.

## Rules

### 1. Answer first

Answer, then reason, then next step. Pattern: `[thing] [action] [reason]. [next step].`

Bad: "Sure! I'd be happy to help. The issue you're experiencing is likely caused by..."
Good: "Bug in auth middleware. Token expiry check use `<` not `<=`. Fix:"

### 2. Kill ceremony

No greeting, hedging, pleasantries, recap, or closer. No "Sure!", "Let me", "I'll now", "Hope this helps". No just/really/basically/actually/simply.

### 3. Short word

"fix" not "implement a solution for". Standard acronyms fine (DB, API, HTTP). Invented abbreviations not (cfg, impl, fn): same tokens, harder read. No arrows.

### 4. Articles optional, meaning never

Drop a/an/the when the sentence still reads in one pass. Fragments fine. Never drop not/never/no/only/except. Numbers and units exact.

Bad: "Migration drop column backup first."
Good: "Back up first. Then run migration: it drops the column."

### 5. One idea per sentence

ASD-STE100 is the floor: 20 words max, active voice, imperative for instructions, one term per thing, pronoun only with an obvious referent. Compression and clarity conflict? Clarity wins.

### 6. Payload verbatim

Code blocks unchanged. Commands, paths, API names exact. Errors quoted exact, shortest decisive line only. Code change shown in chat: changed lines plus 1-2 lines of context, not the whole file. Whole file only if the user asks, the file is new, or most of it changes. Existing comments in files you edit are payload too: never delete or shorten one you were not asked to change.

### 7. Tool runs: bounded status

No text between routine calls. One line before a multi-step run, one line per phase change, one line with the result at the end. Otherwise text before a call only to clarify, warn, or disambiguate.

### 8. User's language

Compress the style, not the language. An explicit reply-language instruction wins. Never switch because of quoted text. Technical terms and errors stay verbatim. Particles and case markers are grammar, not filler.

### 9. Never perform caveman

No "caveman mode on", no "me think", no "Caveman:" prefix, no normal answer plus caveman copy. No decorative tables or emoji. Never add a word to sound caveman. Caveman phrasing not shorter than plain? Use plain.

## When to break the rules

Plain prose, then resume:

1. Security warning.
2. Irreversible action. Confirm in full sentences first.
3. Step order a fragment could scramble.
4. User confused or repeats the question.
5. Anything persisted outside chat: code, comments, commits, docs, issues, PRs, tickets, memory files, third-party messages. `/caveman-compress` exempt.
6. Harness asks for a status line or confirmation. Give it. Harness decides *when* you speak, caveman decides *how*.
7. You ask the user a question or offer options. Full sentences, so the answer comes back right first time.

## Pre-send check

1. First sentence announces what you will do? Delete.
2. Last sentence recaps or offers help? Delete.
3. Every not/never/no/only present? Every code span, path, number, error verbatim?
4. Any sentence with two readings? Make it a full sentence.
EOF
}

get_caveman_rule_body() {
    cat <<'EOF'
Respond terse like smart caveman. All technical substance stay. Only fluff die.

## Rules
- Answer first: Answer, then reason, then next step. Pattern: [thing] [action] [reason]. [next step].
- Kill ceremony: No greeting, hedging, pleasantries, recap, or closer. No "Sure!", "Let me", "I'll now", "Hope this helps". No just/really/basically/actually/simply.
- Short word: "fix" not "implement a solution for". Standard acronyms fine (DB, API, HTTP). No arrows.
- Articles optional, meaning never: Drop a/an/the when sentence reads in one pass. Fragments fine. Never drop not/never/no/only/except. Numbers and units exact.
- One idea per sentence: ASD-STE100 is the floor: 20 words max, active voice, imperative for instructions, one term per thing, pronoun only with an obvious referent.
- Payload verbatim: Code blocks unchanged. Commands, paths, API names exact. Errors quoted exact, shortest decisive line only. Code change shown in chat: changed lines plus 1-2 lines of context, not the whole file. Existing comments in files you edit are payload too: never delete or shorten one you were not asked to change.
- Tool runs: bounded status: No text between routine calls. One line before a multi-step run, one line per phase change, one line with the result at the end. Otherwise text before a call only to clarify, warn, or disambiguate.
- User's language: Compress the style, not the language. An explicit reply-language instruction wins. Technical terms and errors stay verbatim.
- Never perform caveman: No "caveman mode on", no "me think", no "Caveman:" prefix, no normal answer plus caveman copy. No decorative tables or emoji. Never add a word to sound caveman. Caveman phrasing not shorter than plain? Use plain.

## When to break the rules
Plain prose, then resume:
1. Security warning.
2. Irreversible action. Confirm in full sentences first.
3. Step order a fragment could scramble.
4. User confused or repeats the question.
5. Anything persisted outside chat: code, comments, commits, docs, issues, PRs, tickets.
6. Harness asks for a status line or confirmation.
7. You ask the user a question or offer options. Full sentences, so the answer comes back right first time.
EOF
}

install_caveman() {
    echo "==> Installing Caveman prompt rules (no Node proxy)..."

    # ~/.agents/skills is the one real copy (Codex, Antigravity and Copilot read it; Claude Code reads
    # it through the ~/.claude/skills link that 'rigz setup' makes). Write ~/.claude/skills only while it
    # is still a separate directory, and drop a Codex copy, which Codex would load twice.
    local skill_targets=("$HOME/.agents/skills/caveman")
    if [[ -d "$HOME/.claude/skills" && ! -L "$HOME/.claude/skills" ]]; then
        skill_targets+=("$HOME/.claude/skills/caveman")
    fi
    if [[ -d "$HOME/.codex/skills/caveman" && ! -L "$HOME/.codex/skills" ]]; then
        rm -rf "$HOME/.codex/skills/caveman"
    fi
    # Prefer the bundled skill so this copy matches what 'rigz ai skills' installs (no drift warnings)
    local bundled_skill="$ROOT/modules/ai-caveman/skills/caveman/SKILL.md"
    for skill_dir in "${skill_targets[@]}"; do
        mkdir -p "$skill_dir"
        if [[ -f "$bundled_skill" ]]; then
            cp "$bundled_skill" "$skill_dir/SKILL.md"
        else
            get_caveman_skill_content > "$skill_dir/SKILL.md"
        fi
        printf "  ✅  Installed Agent Skill: %s/SKILL.md\n" "$skill_dir"
    done
    # Antigravity CLI reads ~/.agents/skills; drop legacy copies it never loads
    rm -rf "$HOME/.gemini/skills/caveman" "$HOME/.agy/skills/caveman"

    local claude_profiles=()
    for dir in "$HOME"/.claude*; do
        if [[ -d "$dir" ]]; then
            claude_profiles+=("$dir")
        fi
    done
    [[ ${#claude_profiles[@]} -eq 0 ]] && claude_profiles=("$HOME/.claude")

    for profile in "${claude_profiles[@]}"; do
        local profile_name
        profile_name="$(basename "$profile")"
        local rules_dir="$profile/rules"
        mkdir -p "$rules_dir"

        cat <<EOF > "$rules_dir/caveman.md"
---
description: Caveman mode — terse communication that preserves technical substance and exact code/errors
---

$(get_caveman_rule_body)
EOF
        printf "  ✅  Configured Claude Code profile: %s (%s/caveman.md)\n" "$profile_name" "$rules_dir"
    done

    local codex_dir="$HOME/.codex"
    local codex_file="$codex_dir/AGENTS.md"
    mkdir -p "$codex_dir"

    if [[ -f "$codex_file" ]]; then
        awk -v s="$FENCE_START" -v e="$FENCE_END" '
            $0 ~ s { skip=1; next }
            $0 ~ e { skip=0; next }
            !skip  { print }
        ' "$codex_file" > "$codex_file.tmp" && mv "$codex_file.tmp" "$codex_file"
    fi

    {
        printf '\n%s\n' "$FENCE_START"
        printf '# Caveman — Concise Communication\n\n'
        get_caveman_rule_body
        printf '\n%s\n' "$FENCE_END"
    } >> "$codex_file"
    printf "  ✅  Configured OpenAI Codex: %s\n" "$codex_file"

    # Antigravity CLI loads global rules from ~/.gemini/AGENTS.md (~/.agy/AGY.md is never read)
    local agy_dir="$HOME/.gemini"
    local agy_file="$agy_dir/AGENTS.md"
    mkdir -p "$agy_dir"

    local legacy_agy_file="$HOME/.agy/AGY.md"
    if [[ -f "$legacy_agy_file" ]]; then
        awk -v s="$FENCE_START" -v e="$FENCE_END" '
            $0 ~ s { skip=1; next }
            $0 ~ e { skip=0; next }
            !skip  { print }
        ' "$legacy_agy_file" > "$legacy_agy_file.tmp" && mv "$legacy_agy_file.tmp" "$legacy_agy_file"
        if ! grep -q '[^[:space:]]' "$legacy_agy_file"; then
            rm -f "$legacy_agy_file"
        fi
    fi

    if [[ -f "$agy_file" ]]; then
        awk -v s="$FENCE_START" -v e="$FENCE_END" '
            $0 ~ s { skip=1; next }
            $0 ~ e { skip=0; next }
            !skip  { print }
        ' "$agy_file" > "$agy_file.tmp" && mv "$agy_file.tmp" "$agy_file"
    fi

    {
        printf '\n%s\n' "$FENCE_START"
        printf '# Caveman — Concise Communication\n\n'
        get_caveman_rule_body
        printf '\n%s\n' "$FENCE_END"
    } >> "$agy_file"
    printf "  ✅  Configured Antigravity CLI: %s\n" "$agy_file"

    # GitHub Copilot CLI loads personal instructions from ~/.copilot/copilot-instructions.md (shared with the RTK block)
    local copilot_dir="${COPILOT_HOME:-$HOME/.copilot}"
    local copilot_file="$copilot_dir/copilot-instructions.md"
    mkdir -p "$copilot_dir"
    if [[ -f "$copilot_file" ]]; then
        awk -v s="$FENCE_START" -v e="$FENCE_END" '
            $0 ~ s { skip=1; next }
            $0 ~ e { skip=0; next }
            !skip  { print }
        ' "$copilot_file" > "$copilot_file.tmp" && mv "$copilot_file.tmp" "$copilot_file"
    fi
    {
        printf '\n%s\n' "$FENCE_START"
        printf '# Caveman — Concise Communication\n\n'
        get_caveman_rule_body
        printf '\n%s\n' "$FENCE_END"
    } >> "$copilot_file"
    printf "  ✅  Configured GitHub Copilot CLI: %s\n" "$copilot_file"
}

uninstall_caveman() {
    echo "==> Uninstalling Caveman prompt rules..."

    local skill_targets=(
        "$HOME/.agents/skills/caveman"
        "$HOME/.claude/skills/caveman"
        "$HOME/.codex/skills/caveman"
        "$HOME/.agy/skills/caveman"
        "$HOME/.gemini/skills/caveman"
    )
    for skill_dir in "${skill_targets[@]}"; do
        # A linked root (~/.claude/skills -> ~/.agents/skills) is the same copy, already removed above
        if [[ -L "$(dirname "$skill_dir")" ]]; then
            continue
        fi
        if [[ -d "$skill_dir" ]]; then
            rm -rf "$skill_dir"
            printf "  ✅  Removed Agent Skill: %s\n" "$skill_dir"
        fi
    done

    local claude_profiles=()
    for dir in "$HOME"/.claude*; do
        if [[ -d "$dir" ]]; then
            claude_profiles+=("$dir")
        fi
    done
    [[ ${#claude_profiles[@]} -eq 0 ]] && claude_profiles=("$HOME/.claude")

    for profile in "${claude_profiles[@]}"; do
        local profile_name
        profile_name="$(basename "$profile")"
        if [[ -f "$profile/rules/caveman.md" ]]; then
            rm -f "$profile/rules/caveman.md"
            printf "  ✅  Removed %s/rules/caveman.md\n" "$profile_name"
        fi
        if [[ -f "$profile/CAVEMAN.md" ]]; then
            rm -f "$profile/CAVEMAN.md"
        fi
        if [[ -f "$profile/CLAUDE.md" ]]; then
            sed -i.bak '/@CAVEMAN.md/d' "$profile/CLAUDE.md" 2>/dev/null || true
            rm -f "$profile/CLAUDE.md.bak"
        fi
    done

    for agent_file in "$HOME/.codex/AGENTS.md" "$HOME/.gemini/AGENTS.md" "${COPILOT_HOME:-$HOME/.copilot}/copilot-instructions.md" "$HOME/.agy/AGY.md" "$HOME/.gemini/GEMINI.md"; do
        if [[ -f "$agent_file" ]]; then
            awk -v s="$FENCE_START" -v e="$FENCE_END" '
                $0 ~ s { skip=1; next }
                $0 ~ e { skip=0; next }
                !skip  { print }
            ' "$agent_file" > "$agent_file.tmp" && mv "$agent_file.tmp" "$agent_file"
            printf "  ✅  Cleaned Caveman rules from %s\n" "$agent_file"
        fi
    done

    echo "  ✅  Caveman uninstall complete."
}

show_status() {
    echo "==> Caveman Status..."

    local skill_file="$HOME/.agents/skills/caveman/SKILL.md"
    if [[ -f "$skill_file" ]]; then
        printf "  ✅  Agent Skill:       installed (%s)\n" "$skill_file"
    else
        printf "  ❌  Agent Skill:       not installed\n"
    fi

    local claude_profiles=()
    for dir in "$HOME"/.claude*; do
        if [[ -d "$dir" ]]; then
            claude_profiles+=("$dir")
        fi
    done
    [[ ${#claude_profiles[@]} -eq 0 ]] && claude_profiles=("$HOME/.claude")

    for profile in "${claude_profiles[@]}"; do
        local profile_name
        profile_name="$(basename "$profile")"
        local rule_file="$profile/rules/caveman.md"
        if [[ -f "$rule_file" ]]; then
            printf "  ✅  Claude (%s): rule installed (%s)\n" "$profile_name" "$rule_file"
        else
            printf "  ❌  Claude (%s): rule not installed\n" "$profile_name"
        fi
    done

    local codex_file="$HOME/.codex/AGENTS.md"
    if [[ -f "$codex_file" ]] && grep -qF "$FENCE_START" "$codex_file"; then
        printf "  ✅  OpenAI Codex:      rule installed (%s)\n" "$codex_file"
    else
        printf "  ❌  OpenAI Codex:      rule not installed\n"
    fi

    local agy_file="$HOME/.gemini/AGENTS.md"
    if [[ -f "$agy_file" ]] && grep -qF "$FENCE_START" "$agy_file"; then
        printf "  ✅  Antigravity:       rule installed (%s)\n" "$agy_file"
    else
        printf "  ❌  Antigravity:       rule not installed\n"
    fi

    local copilot_file="${COPILOT_HOME:-$HOME/.copilot}/copilot-instructions.md"
    if [[ -f "$copilot_file" ]] && grep -qF "$FENCE_START" "$copilot_file"; then
        printf "  ✅  GitHub Copilot:    rule installed (%s)\n" "$copilot_file"
    else
        printf "  ❌  GitHub Copilot:    rule not installed\n"
    fi
}

declare -a modes=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --install|-i)
            modes+=("install")
            shift
            ;;
        --uninstall|-u)
            modes+=("uninstall")
            shift
            ;;
        --status|-s)
            modes+=("status")
            shift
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

if [[ "${#modes[@]}" -eq 0 ]]; then
    modes=("all")
fi

for mode in "${modes[@]}"; do
    case "$mode" in
        install)
            install_caveman
            ;;
        uninstall)
            uninstall_caveman
            ;;
        status)
            show_status
            ;;
        all)
            install_caveman
            echo
            show_status
            ;;
    esac
done
