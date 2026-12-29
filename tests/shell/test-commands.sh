#!/usr/bin/env bash
# Checks the command registry of both systems: the manifest of every module (lib/registry.sh).
#
# An entry is one of three shapes:
#   the same on both systems     {"desc": ..., "args": [...]}
#   one system only              the same, with "os": ["macos"] or ["linux"]
#   one part per system          {"systems": {"macos": {...}, "linux": {...}}}; the script is an
#                                entry script that starts <cmd>.<os>.sh
# This test keeps the registry true to the scripts.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
# shellcheck source=lib/registry.sh
source "$ROOT/lib/registry.sh"
tmp_reg="$(mktemp -d)"
trap 'rm -rf "$tmp_reg"' EXIT
REG="$tmp_reg/commands.json"
registry_json > "$REG"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n%s\n" "$1" "${2:-}" >&2; }

# The script of a command.
script_of() { registry_script_of "$1" "$2"; }

# 1. Shape: a description and arguments where the shape asks for them, and only known systems.
shape="$(jq -r '
    def entry_ok: (.desc | type == "string" and length > 0) and ((.args // []) | type == "array");
    .groups | to_entries[] | .key as $g | .value.commands | to_entries[]
    | select(
        if .value.systems then
            ((.value.systems | keys) != ["linux", "macos"]) or (.value | has("os"))
            or (.value.systems | map(entry_ok) | all | not)
        else
            (.value | entry_ok | not)
            or ((.value.os // ["linux"]) | (length != 1) or (inside(["linux", "macos"]) | not))
        end)
    | "    \($g)/\(.key)"' "$REG")"
if [[ -z "$shape" ]]; then ok "1. every entry has one of the three shapes"; else bad "1. entries with a wrong shape" "$shape"; fi

# 2. Every entry has its script; an entry with one part per system has both parts. The binary runs
# an entry with "builtin" itself, so that one has no script.
missing=""
while IFS=$'\t' read -r group cmd kind; do
    script="$(script_of "$group" "$cmd")"
    [[ -f "$ROOT/$script" ]] || missing+="    $group/$cmd: no $script"$'\n'
    if [[ "$kind" == systems ]]; then
        part="${script%.sh}"
        for os in macos linux; do
            [[ -f "$ROOT/$part.$os.sh" ]] || missing+="    $group/$cmd: no $part.$os.sh"$'\n'
        done
    fi
done < <(jq -r '.groups | to_entries[] | .key as $g | .value.commands | to_entries[]
    | select(.value.builtin | not)
    | [$g, .key, (if .value.systems then "systems" else "plain" end)] | @tsv' "$REG")
if [[ -z "$missing" ]]; then ok "2. every entry has its script, and both parts where it names them"; else bad "2. entries without a script" "$missing"; fi

# 3. Every command script has an entry. In a module, every script beside the manifest is the
# entry script of a command of that module, or a part of one for a system. The files below are
# not commands: helpers that another script starts, and files that setup installs for the shell.
module_helpers=" ai-launchers/antigravity ai-launchers/claude-settings skill-eval/skill-eval-summary apps/apps tool-wsl/op-shim tool-wsl/win-env "
module_names="$(jq -r '.groups[] | .commands | to_entries[] | select(.value.module) | "\(.value.module)/\(.key)"' "$REG")"
orphans=""
for f in "$ROOT"/modules/*/*.sh; do
    [[ -f "$f" ]] || continue
    rel="${f#"$ROOT"/modules/}"; rel="${rel%.sh}"
    case "$rel" in *.macos | *.linux) continue ;; esac
    [[ "$module_helpers" == *" $rel "* ]] && continue
    grep -Fxq -- "$rel" <<<"$module_names" || orphans+="    modules/$rel.sh"$'\n'
done
if [[ -z "$orphans" ]]; then ok "3. every command script has an entry"; else bad "3. scripts without an entry" "$orphans"; fi

# 4. An example names a command of its group, and a system where it has one. The commands of
# the core group have no group word, and an example may set a variable first.
examples="$(jq -r '.groups | to_entries[] | .key as $g | (.value.commands | keys) as $c
    | (.value.examples // [])[]
    | (.cmd | split(" ") | map(select(test("^[A-Z_0-9]+=") | not))) as $w
    | (if $g == "core" then $w[1] else $w[2] end) as $name
    | select(($w[0] != "just") or ($g != "core" and $w[1] != $g) or (($c | index($name)) == null)
        or ((.os // ["linux"]) | (length != 1) or (inside(["linux", "macos"]) | not)))
    | "    \($g): \(.cmd)"' "$REG")"
if [[ -z "$examples" ]]; then ok "4. every example names a command of its group"; else bad "4. examples that name no command" "$examples"; fi

# 5. A manifest has the id of its folder and names its schema, and every module that it needs
# or uses exists.
manifests=""
all_ids=" $(for d in "$ROOT"/modules/*/; do d="${d%/}"; printf '%s ' "${d##*/}"; done)"
for f in "$ROOT"/modules/*/module.json; do
    dir="${f%/module.json}"; id="${dir##*/}"
    [[ "$(jq -r '.id // ""' "$f")" == "$id" ]] || manifests+="    $id: the id is not the name of the folder"$'\n'
    [[ "$id" =~ ^[a-z][a-z0-9-]*$ ]] || manifests+="    $id: the id has a wrong form"$'\n'
    schema="$(jq -r '."$schema" // ""' "$f")"
    [[ -n "$schema" && -f "$dir/$schema" ]] || manifests+="    $id: \$schema does not name a file ($schema)"$'\n'
    while IFS= read -r need; do
        [[ "$all_ids" == *" $need "* ]] || manifests+="    $id: needs or uses $need, which is no module"$'\n'
    done < <(jq -r '((.requires // []) + (.uses // []))[]' "$f")
done
for d in "$ROOT"/modules/*/; do
    [[ -f "${d}module.json" ]] || manifests+="    ${d#"$ROOT"/}: a folder without a manifest"$'\n'
done
if [[ -z "$manifests" ]]; then ok "5. every manifest has the id of its folder, names its schema, and needs modules that exist"; else bad "5. manifests" "$manifests"; fi

printf "command registry tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
