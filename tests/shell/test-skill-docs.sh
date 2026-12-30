#!/usr/bin/env bash
# Guards the texts that name commands of rigz against drift from the manifests of the modules:
# README.md, AGENTS.md, the pages for users in docs/, the rigz-cli and rigz-overlay-authoring
# skills, and the scenarios in evals/.
#
#   1. Every `rigz <group> <cmd>` and `rigz <command>` in a code line exists.
#   2. Every flag after such a command is declared in the manifest of the command. Flags after a
#      bare `--`, or after a flag that takes a command (<args...>), belong to the wrapped command.
#   3. No `rigz ...` code line passes free text in double quotes (zsh history expansion breaks on !).
#   4. The skill names no command of the old tool.
#   5. Every scenario in evals/ has its fields, and its patterns are regular expressions.
#   6. The files in assets/ of the rigz-overlay-authoring skill are those of templates/overlay.
#   7. The workflow of templates/overlay installs the newest release of rigz.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
SKILL_DIR="$ROOT/skills/rigz-cli"
# The skill for authors of an overlay names commands of rigz too.
OVERLAY_SKILL_DIR="$ROOT/skills/rigz-overlay-authoring"
DOCS=("$ROOT/README.md" "$ROOT/AGENTS.md" "$SKILL_DIR/SKILL.md" "$SKILL_DIR"/references/*.md
    "$OVERLAY_SKILL_DIR/SKILL.md" "$OVERLAY_SKILL_DIR"/references/*.md)
# The pages for users name only what is built. The design is left out: it names what is planned.
for page in "$ROOT"/docs/*.md; do
    [[ "$page" == */design.md ]] || DOCS+=("$page")
done

passed=0
failed=0
ok() { printf "  ✔ %s\n" "$1"; passed=$((passed + 1)); }
bad() { printf "  ✖ %s\n%s\n" "$1" "${2:-}" >&2; failed=$((failed + 1)); }

# One registry from every manifest: {"<group>": {"<cmd>": [flag, ...]}}. The commands without a
# group are in the group "core". A command with parts for each system has the flags of all.
registry="$(jq -s '
    [.[] | (.groups // {}) | to_entries[] | .key as $g | (.value.commands // {}) | to_entries[]
        | {g: $g, c: .key, flags: ([(.value.args // [])[], ((.value.systems // {}) | to_entries[] | (.value.args // [])[])]
            | map(.name))}]
    | reduce .[] as $e ({}; .[$e.g][$e.c] = ((.[$e.g][$e.c] // []) + $e.flags))' "$ROOT"/modules/*/module.json)"
known="$(jq -r 'to_entries[] | .key as $g | .value | keys[] | "\($g) \(.)"' <<<"$registry")"
groups_re="$(jq -r 'keys | map(select(. != "core")) | join("|")' <<<"$registry")"
core_re="$(jq -r '.core | keys | join("|")' <<<"$registry")"
# The commands of the binary itself; their flags are in their own help, not in a manifest.
builtin_re="help|migrate|module|overlay|pkg|shell|step"
# The group of the overlay in the examples of the overlay skill and of docs/overlays.md: no module
# of rigz has it.
example_re="net"

declared_flags() {
    jq -r --arg g "$1" --arg c "$2" '(.[$g][$c] // [])[] | scan("--?[A-Za-z0-9][A-Za-z0-9-]*")' <<<"$registry"
    printf '%s\n' -h --help
}
passthrough_flags() {
    jq -r --arg g "$1" --arg c "$2" '(.[$g][$c] // [])[] | select(test("\\.\\.\\.")) | scan("--?[A-Za-z0-9][A-Za-z0-9-]*")' <<<"$registry"
}

# Prints "file:line<TAB>text" for the code lines (fenced blocks and `inline` spans) that call rigz.
code_lines() {
    local f
    for f in "$@"; do
        awk -v file="${f#"$ROOT"/}" '
            /^[[:space:]]*```/ { fence = !fence; output = fence && /```(text|json)[[:space:]]*$/; next }
            # A block of the kind "text" or "json" holds what rigz printed: only its prompt lines are calls.
            fence && output && !/^\$ / { next }
            fence && /(^|[ |;(.\/])rigz / { print file ":" NR "\t" $0; next }
            !fence {
                line = $0
                while (match(line, /`[^`]*`/)) {
                    span = substr(line, RSTART + 1, RLENGTH - 2)
                    # A span that starts with "rigz:" quotes a message of rigz, and is no call.
                    if (span !~ /^rigz: / && span ~ /(^|[ |;(.\/])rigz /) print file ":" NR "\t" span
                    line = substr(line, RSTART + RLENGTH)
                }
            }
        ' "$f"
    done
}

# check_calls reads "place<TAB>text" lines and fills unknown and bad_flags.
unknown=""
bad_flags=""
check_calls() {
    local loc text first second rest group cmd flags stops args_part tok
    while IFS=$'\t' read -r loc text; do
        text="${text%%#*}"
        while [[ "$text" =~ (^|[[:space:]|\;\(./])rigz[[:space:]]+([a-z-]+)([[:space:]]+([a-z-]+))?(.*)$ ]]; do
            first="${BASH_REMATCH[2]}"
            second="${BASH_REMATCH[4]}"
            rest="${BASH_REMATCH[5]}"
            if [[ "$first" == -* || "$first" =~ ^($builtin_re)$ || "$first" =~ ^($example_re)$ ]]; then
                text="$rest"; continue
            elif [[ "$first" =~ ^($groups_re)$ ]]; then
                group="$first"; cmd="$second"
                [[ -z "$cmd" ]] && { text="$rest"; continue; }
            elif [[ "$first" =~ ^($core_re)$ ]]; then
                group="core"; cmd="$first"; rest="${second:+ $second}$rest"
            else
                unknown+="    $loc: rigz $first${second:+ $second}"$'\n'
                text="$rest"; continue
            fi
            if ! grep -qx "$group $cmd" <<<"$known"; then
                unknown+="    $loc: rigz $group $cmd"$'\n'
                text="$rest"; continue
            fi
            # setup, doctor and update take the flags of the engine (rigz setup -h).
            if [[ "$group" == core && "$cmd" =~ ^(setup|doctor|update)$ ]]; then
                flags="$(printf '%s\n' -n --dry-run -f --fix --uninstall -j --json -v --verbose -q --quiet -h --help)"
            else
                flags="$(declared_flags "$group" "$cmd")"
            fi
            stops="$(passthrough_flags "$group" "$cmd")"
            args_part="${rest%%[|;&]*}"
            args_part="${args_part%%\`*}"
            for tok in $args_part; do
                [[ "$tok" == "--" ]] && break
                [[ "$tok" =~ ^--?[A-Za-z][A-Za-z0-9-]*$ ]] || continue
                grep -qxF -- "$tok" <<<"$flags" || bad_flags+="    $loc: rigz $group $cmd $tok"$'\n'
                [[ -n "$stops" ]] && grep -qxF -- "$tok" <<<"$stops" && break
            done
            text="$rest"
        done
    done
}

check_calls < <(code_lines "${DOCS[@]}")
# The commands that a scenario expects are checked like a line of a document.
scenarios=()
while IFS= read -r f; do scenarios+=("$f"); done < <(find "$ROOT/evals/scenarios" -name '*.json' 2>/dev/null | sort)
for f in ${scenarios[@]+"${scenarios[@]}"}; do
    check_calls < <(jq -r --arg f "${f#"$ROOT"/}" '(.example // [])[] | "\($f)\t\(.)"' "$f")
done

if [[ -z "$unknown" ]]; then
    ok "1. every rigz command in the README, AGENTS, the skill and the scenarios exists"
else
    bad "1. a text names a command that no module has" "$unknown"
fi
if [[ -z "$bad_flags" ]]; then
    ok "2. every flag in an example is declared in the manifest of its command"
else
    bad "2. a text uses a flag that the manifest does not declare" "$bad_flags"
fi

dq="$(code_lines "${DOCS[@]}" | awk -F'\t' '{ sub(/[[:space:]]#.*/, "", $2) } $2 ~ /rigz [a-z].*"/ && $2 !~ /eval "\$\(rigz shell init (zsh|bash)\)"/ { print "    " $1 ": " $2 }')"
if [[ -z "$dq" ]]; then
    ok "3. the examples put free text in single quotes"
else
    bad "3. an example uses double quotes (zsh history expansion breaks on !)" "$dq"
fi

old="$(grep -nE '(^|[^a-z-])(tzh|just setup|justz help)([^a-z-]|$)|config/commands\.json|scripts/<group>' "$SKILL_DIR/SKILL.md" "$SKILL_DIR"/references/*.md || true)"
if [[ -z "$old" ]]; then
    ok "4. the skill names no command or file of the old tool"
else
    bad "4. the skill names the old tool" "$old"
fi

wrong=""
for f in ${scenarios[@]+"${scenarios[@]}"}; do
    if ! jq -e '
        (.id | type == "string" and test("^[a-z0-9-]+$")) and (.prompt | type == "string" and length > 20)
        and (.expect | type == "array" and length > 0 and all(.[]; (.why | type == "string") and (.run | type == "string")))
        and (.forbid | type == "array" and all(.[]; (.why | type == "string") and (.run | type == "string")))
        and (.example | type == "array" and length > 0)
        and ((keys - ["id", "prompt", "expect", "forbid", "example", "needsPerson"]) == [])' "$f" >/dev/null 2>&1; then
        wrong+="    ${f#"$ROOT"/}: a field is missing, has the wrong type, or is not known"$'\n'
        continue
    fi
    [[ "$(jq -r '.id' "$f")" == "$(basename "$f" .json)" ]] || wrong+="    ${f#"$ROOT"/}: the id is not the file name"$'\n'
    while IFS= read -r pattern; do
        rc=0
        grep -qE -- "$pattern" <<<"" 2>/dev/null || rc=$?
        [[ "$rc" -le 1 ]] || wrong+="    ${f#"$ROOT"/}: not a regular expression: $pattern"$'\n'
    done < <(jq -r '(.expect + .forbid)[].run' "$f")
    # The example of a scenario is a run that passes it: the grader must agree.
    if ! jq -r '.example[]' "$f" | bash "$ROOT/evals/grade.sh" "$f" - >/dev/null 2>&1; then
        report="$(jq -r '.example[]' "$f" | bash "$ROOT/evals/grade.sh" "$f" - 2>&1 || true)"
        wrong+="    ${f#"$ROOT"/}: its own example does not pass: $(grep -E '✖' <<<"$report" | tr '\n' ' ' || true)"$'\n'
    fi
done
if [[ ${#scenarios[@]} -ge 8 && -z "$wrong" ]]; then
    ok "5. the ${#scenarios[@]} scenarios are well formed, and the example of each one passes its own rules"
else
    bad "5. the scenarios (${#scenarios[@]} found, at least 8 wanted)" "$wrong"
fi

# The skill for authors carries the files of templates/overlay, because an installed rigz has
# no checkout: a copy that differs would teach an old justfile or an old workflow.
differ=""
for f in justfile config/commands.json ci/check.yml; do
    cmp -s "$ROOT/templates/overlay/$f" "$OVERLAY_SKILL_DIR/assets/$f" || differ+="    $f"$'\n'
done
if [[ -z "$differ" ]]; then
    ok "6. the overlay skill carries the files of templates/overlay as they are"
else
    bad "6. a file of skills/rigz-overlay-authoring/assets differs from templates/overlay (copy it again)" "$differ"
fi

# 7. The workflow for the CI of an overlay installs a release of rigz by its version. It names
# the newest release of the changelog, so that a release of rigz raises it: an overlay that copies
# the file must not start with an old rigz.
newest="$(sed -n 's/^## \([0-9][0-9.]*\) - .*/\1/p' "$ROOT/CHANGELOG.md" | head -n 1)"
named="$(sed -n 's/^ *RIGZ_VERSION: "\(.*\)"$/\1/p' "$ROOT/templates/overlay/ci/check.yml")"
if [[ -n "$newest" && "$named" == "$newest" ]]; then
    ok "7. the workflow of templates/overlay installs the newest release of rigz ($newest)"
else
    bad "7. templates/overlay/ci/check.yml installs rigz ${named:-nothing}, and the newest release of the changelog is ${newest:-unknown}" "change RIGZ_VERSION, and copy the file to the assets of the skill"
fi

printf "skill and docs tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
