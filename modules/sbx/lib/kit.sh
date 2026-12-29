# shellcheck shell=bash
# The sandbox kit, and the extension point sbx.kit (docs/design.md, "Extension points"): one
# module can put its own kit in the place of the kit of rigz, for example a kit whose agents
# reach their models through a gateway. Sourced by the commands of the sbx group.
#
# The file ext/sbx.kit.sh of the owner is sourced here. It defines sbx_kit_dir and may define
# the others:
#
#   sbx_kit_dir
#       Prints the folder of the kit. It holds ai-sandbox.yaml, the kit file that sbx reads.
#   sbx_kit_agents
#       Prints the agents that the kit can start, one per line. Without it: every agent.
#   sbx_kit_args <agent>
#       Prints one "name=value" per line; each becomes a --kit-arg of sbx. A code other than 0
#       stops the command: the kit is not ready. It prints the reason and the fix to the
#       error output.
#   sbx_kit_setup [args...]
#       Runs in the place of the steps of 'rigz sbx setup', with its arguments: the kit of the
#       owner has its own credentials.
#   sbx_kit_verify [args...]
#       Runs in the place of the checks of 'rigz sbx verify'.
#   sbx_kit_check
#       Prints the state of what the kit needs, as lines of 'rigz sbx doctor'.
#
# Without an owner, every command uses the kit of rigz.
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

SBX_KIT_FILE="ai-sandbox.yaml"
SBX_KIT_OWNER=0
if extension_source sbx.kit; then
    if ! declare -F sbx_kit_dir >/dev/null; then
        echo "❌ The module that claims sbx.kit does not define sbx_kit_dir (ext/sbx.kit.sh)." >&2
        exit 1
    fi
    SBX_KIT_OWNER=1
fi

# sbx_kit_path: print the folder of the kit in use.
sbx_kit_path() {
    local dir
    if [[ "$SBX_KIT_OWNER" == 1 ]]; then
        dir="$(sbx_kit_dir)"
        if [[ ! -f "$dir/$SBX_KIT_FILE" ]]; then
            echo "❌ The kit of the module that claims sbx.kit has no $SBX_KIT_FILE: $dir" >&2
            return 1
        fi
        printf '%s\n' "$dir"
        return 0
    fi
    printf '%s\n' "$RIGZ_ROOT/modules/sbx/assets/ai-sandbox"
}

# sbx_kit_has <function>: succeeds when the owner of the kit defines the function.
sbx_kit_has() {
    [[ "$SBX_KIT_OWNER" == 1 ]] && declare -F "$1" >/dev/null
}

# sbx_kit_allows <agent>: succeeds when the kit in use can start the agent. On a refusal it
# prints the agents that the kit has.
sbx_kit_allows() {
    sbx_kit_has sbx_kit_agents || return 0
    local have
    have="$(sbx_kit_agents)"
    grep -Fxq -- "$1" <<<"$have" && return 0
    echo "❌ The sandbox kit in use has no agent '$1' (it has: $(paste -sd' ' - <<<"$have"))" >&2
    return 1
}

# sbx_kit_arg_flags <agent>: fill the array SBX_KIT_ARGS with the --kit-arg words of the owner.
sbx_kit_arg_flags() {
    SBX_KIT_ARGS=()
    sbx_kit_has sbx_kit_args || return 0
    local lines line
    lines="$(sbx_kit_args "$1")" || return $?
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        if [[ "$line" != [a-z_]*=* ]]; then
            echo "❌ The sandbox kit gave an argument that is not name=value: $line" >&2
            return 1
        fi
        SBX_KIT_ARGS+=(--kit-arg "$line")
    done <<<"$lines"
}
