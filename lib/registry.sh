# shellcheck shell=bash
# The command registry for shell code: the manifest of every module (modules/<id>/module.json).
# rigz reads the same files (internal/registry); a test that must run without the binary reads
# them through these functions.

# registry_files: one path per line.
registry_files() {
    local f
    for f in "$RIGZ_ROOT"/modules/*/module.json; do
        [[ -f "$f" ]] && printf '%s\n' "$f"
    done
    return 0
}

# registry_json: every group and command as one document. A command carries "module", the id of
# its module. A group takes its title from the first file that gives one, and
# its examples from all of them.
registry_json() {
    local files=()
    local f
    while IFS= read -r f; do files+=("$f"); done < <(registry_files)
    jq -n '
        reduce inputs as $m ({};
            ($m.id // "") as $id
            | reduce (($m.groups // {}) | to_entries[]) as $g (.;
                .groups[$g.key] |= ((. // {}) as $have
                    | $have + ($g.value | del(.commands)) + ($have | del(.commands))
                    | (($have.examples // []) + ($g.value.examples // [])) as $examples
                    | (if ($examples | length) > 0 then .examples = $examples else . end)
                    | .commands = (($have.commands // {})
                        + (($g.value.commands // {}) | map_values(. + {module: $id})))))
            | . + ($m | del(.groups, .id, ."$schema", .desc)))' "${files[@]}"
}

# registry_script_of <group> <command>: the entry script of a command, relative to the root.
registry_script_of() {
    local group="$1" cmd="$2" f
    for f in "$RIGZ_ROOT"/modules/*/module.json; do
        [[ -f "$f" ]] || continue
        if jq -e --arg g "$group" --arg c "$cmd" '.groups[$g].commands[$c] != null' "$f" >/dev/null; then
            f="${f%/module.json}"
            printf 'modules/%s/%s.sh\n' "${f##*/}" "$cmd"
            return 0
        fi
    done
    return 1
}
