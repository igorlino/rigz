# shellcheck shell=bash
# The dev container tier of the launchers (-s devcontainer, dc-<agent>): the agent starts
# inside the dev container of the project, with the toolchain of the project.
#
# The sign-in happens inside the container and stays there. The Feature rigz-agents
# (features/src/rigz-agents) keeps it in one volume for each agent and each container, so a
# rebuild keeps it. The launcher adds that Feature when it starts the container, and passes no
# variable of the host: a key or a token of the host does not reach the agent through it.
#
# The container is no boundary for code that is not trusted, and the agent can read its own
# sign-in. The launcher says so at each start.
#
# The dev container CLI and Docker are programs of the host. RIGZ_DC_FEATURE names another
# address of the Feature (tests, and a registry of your own).
#
# The file is sourced by agent-runner.sh, which sets AGENT_KEY, AGENT_LABEL, AGENT_BIN,
# EXTRA_DIRS_RAW and AGENT_PASSTHROUGH_ARGS.

DC_FEATURE="${RIGZ_DC_FEATURE:-ghcr.io/igorlino/rigz/rigz-agents:0}"
DC_STATE_DIR="/var/lib/rigz-agents"

# dc_workspace: print the folder of the project, which is the current folder or the nearest
# folder above it that has a devcontainer.json in one of the two places that need no choice.
dc_workspace() {
    local dir
    dir="$(pwd -P)"
    while :; do
        if [[ -f "$dir/.devcontainer/devcontainer.json" || -f "$dir/.devcontainer.json" ]]; then
            printf '%s\n' "$dir"
            return 0
        fi
        [[ "$dir" == / || -z "$dir" ]] && return 1
        dir="$(dirname "$dir")"
    done
}

# dc_has_named_configs: 0 when the current folder has a devcontainer.json in a folder below
# .devcontainer only, which the launcher does not choose between.
dc_has_named_configs() {
    local f
    for f in "$PWD"/.devcontainer/*/devcontainer.json; do
        [[ -f "$f" ]] && return 0
    done
    return 1
}

# dc_lock <workspace>: take the lock of the project, so that two launches at one time do not
# each make a container. The lock is a folder with the id of this process; a lock whose process
# is gone is taken over. It waits for a launch that builds, and gives up after 20 minutes.
DC_LOCK=""
dc_lock() {
    local workspace="$1" dir owner waited=0
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/rigz/dc-locks"
    mkdir -p "$dir"
    DC_LOCK="$dir/$(printf '%s' "$workspace" | cksum | tr -d ' \t').lock"
    while ! mkdir "$DC_LOCK" 2>/dev/null; do
        owner="$(cat "$DC_LOCK/pid" 2>/dev/null || true)"
        if [[ -n "$owner" ]] && ! kill -0 "$owner" 2>/dev/null; then
            rm -rf "$DC_LOCK"
            continue
        fi
        if [[ "$waited" -eq 0 ]]; then
            echo "ℹ️  Another launch starts this dev container; waiting for it..." >&2
        fi
        if [[ "$waited" -ge 1200 ]]; then
            echo "❌ Another launch has held the start of this dev container for 20 minutes. When no launch runs, remove: $DC_LOCK" >&2
            DC_LOCK=""
            exit 4
        fi
        sleep 2
        waited=$((waited + 2))
    done
    printf '%s\n' "$$" > "$DC_LOCK/pid"
}
dc_unlock() {
    [[ -n "$DC_LOCK" ]] && rm -rf "$DC_LOCK"
    DC_LOCK=""
}

# dc_exec <workspace> <words...>: run the words in the container, with no terminal input.
dc_exec() {
    local workspace="$1"
    shift
    devcontainer exec --workspace-folder "$workspace" "$@" </dev/null
}

# dc_signed_in <workspace>: 0 when the agent is signed in inside the container, 1 when it is
# not. Copilot has no command that says: in a container, which has no keyring, it keeps its
# token in config.json of its folder, so the launcher looks for that key and reads no value.
dc_signed_in() {
    local workspace="$1" out
    case "$AGENT_KEY" in
        claude)
            out="$(dc_exec "$workspace" "$AGENT_BIN" auth status 2>/dev/null || true)"
            [[ "$out" =~ \"loggedIn\"[[:space:]]*:[[:space:]]*true ]]
            ;;
        codex)
            dc_exec "$workspace" "$AGENT_BIN" login status >/dev/null 2>&1
            ;;
        agy | antigravity)
            dc_exec "$workspace" "$AGENT_BIN" login --status >/dev/null 2>&1
            ;;
        copilot)
            # shellcheck disable=SC2016  # the container expands the variables
            dc_exec "$workspace" sh -c 'grep -q "\"token\"" "${COPILOT_HOME:-$HOME/.copilot}/config.json"' >/dev/null 2>&1
            ;;
        *) return 1 ;;
    esac
}

# run_agent_devcontainer <codex profile> <dry run: 0|1> <rebuild: 0|1>
run_agent_devcontainer() {
    local profile="$1" dry_run="$2" rebuild="$3"
    local workspace features up_cmd exec_cmd up_log state_key agent_args=() state=0

    if [[ ${#EXTRA_DIRS_RAW[@]} -gt 0 ]]; then
        echo "❌ -d/--dir does not work with -s devcontainer: the folders of a dev container are the mounts of its devcontainer.json." >&2
        exit 2
    fi
    if [[ -n "$profile" && "$AGENT_KEY" != codex ]]; then
        echo "❌ -P/--profile is for Codex only." >&2
        exit 2
    fi

    if ! workspace="$(dc_workspace)"; then
        if dc_has_named_configs; then
            echo "❌ This folder has a devcontainer.json only in folders below .devcontainer, and the launcher does not choose between them. It reads .devcontainer/devcontainer.json or .devcontainer.json." >&2
        else
            echo "❌ No devcontainer.json in this folder or above it. The lines to start with: rigz tool devcontainer -s" >&2
        fi
        exit 4
    fi

    features="$(jq -cn --arg f "$DC_FEATURE" '{($f): {}}')"
    up_cmd=(devcontainer up --workspace-folder "$workspace" --additional-features "$features")
    [[ "$rebuild" -eq 1 ]] && up_cmd+=(--remove-existing-container)
    [[ -n "$profile" ]] && agent_args+=(-s "$profile")
    if [[ ${#AGENT_PASSTHROUGH_ARGS[@]} -gt 0 ]]; then
        agent_args+=("${AGENT_PASSTHROUGH_ARGS[@]}")
    fi
    exec_cmd=(devcontainer exec --workspace-folder "$workspace" "$AGENT_BIN" ${agent_args[@]+"${agent_args[@]}"})

    if [[ "$dry_run" -eq 1 ]]; then
        printf '%q ' "${up_cmd[@]}"
        printf '\n'
        printf '%q ' "${exec_cmd[@]}"
        printf '\n'
        return 0
    fi

    if ! command -v devcontainer &>/dev/null; then
        echo "❌ The dev container CLI (devcontainer) is not installed. Run: rigz tool devcontainer -i" >&2
        exit 3
    fi
    if ! command -v docker &>/dev/null || ! docker info >/dev/null 2>&1; then
        echo "❌ Docker does not answer. Start Docker, then run this again." >&2
        exit 3
    fi

    echo "ℹ️  ${AGENT_LABEL} runs in the dev container of $workspace. The container is no boundary for code that you do not trust, and the agent can read its own sign-in; for more, use sbx-${AGENT_KEY}." >&2
    echo "==> Starting the dev container (the first start builds it, which takes time)..." >&2
    # The CLI writes the whole build to the error output: it is shown only when the start fails.
    up_log="$(mktemp)"
    dc_lock "$workspace"
    trap dc_unlock EXIT
    if ! "${up_cmd[@]}" >/dev/null 2>"$up_log" </dev/null; then
        dc_unlock
        tail -n 40 "$up_log" >&2
        rm -f "$up_log"
        echo "❌ The dev container did not start; the lines above say why. Check the file: rigz tool devcontainer -c" >&2
        exit 1
    fi
    rm -f "$up_log"
    dc_unlock
    trap - EXIT

    # A container that another tool made has no volume for the sign-in.
    state_key="$AGENT_KEY"
    [[ "$state_key" == antigravity ]] && state_key=agy
    if ! dc_exec "$workspace" test -d "$DC_STATE_DIR/$state_key" 2>/dev/null; then
        echo "❌ This dev container was made without the Feature $DC_FEATURE, so a sign-in would be lost with the container." >&2
        echo "   Build it again with the Feature: rigz ai ${AGENT_KEY} -s devcontainer --rebuild" >&2
        echo "   That removes the container and what is only in it; the folder of the project stays." >&2
        exit 4
    fi
    # shellcheck disable=SC2016  # the container expands $1
    if ! dc_exec "$workspace" sh -c 'command -v "$1" >/dev/null' sh "$AGENT_BIN" 2>/dev/null; then
        echo "❌ '${AGENT_BIN}' is not installed in the dev container. Add the rigz Feature (rigz tool devcontainer -s) or install ${AGENT_BIN} in the image, then: rigz ai ${AGENT_KEY} -s devcontainer --rebuild" >&2
        exit 3
    fi

    dc_signed_in "$workspace" || state=$?
    if [[ "$state" -eq 1 ]]; then
        if [[ ! -t 0 || ! -t 1 ]]; then
            echo "❌ ${AGENT_LABEL} is not signed in inside this dev container, and nobody is at a terminal to sign in." >&2
            echo "   Sign in once, in a terminal of this folder: dc-${AGENT_KEY}" >&2
            exit 3
        fi
        if [[ "$AGENT_KEY" == codex ]]; then
            echo "==> Codex is not signed in inside this dev container. Signing in with a device code..." >&2
            devcontainer exec --workspace-folder "$workspace" "$AGENT_BIN" login --device-auth || {
                echo "❌ The sign-in did not finish." >&2
                exit 3
            }
        elif [[ "$AGENT_KEY" == agy || "$AGENT_KEY" == antigravity ]]; then
            # A container has no browser: the agent prints the address and takes the code.
            echo "==> Antigravity is not signed in inside this dev container. Signing in..." >&2
            devcontainer exec --workspace-folder "$workspace" "$AGENT_BIN" login --no-browser || {
                echo "❌ The sign-in did not finish." >&2
                exit 3
            }
        elif [[ "$AGENT_KEY" == copilot ]]; then
            # The browser sign-in of Copilot calls back to the container, which the browser of
            # the host does not reach. The device code needs no call back.
            echo "==> Copilot is not signed in inside this dev container. Signing in with a device code..." >&2
            echo "ℹ️  A container has no keyring, so Copilot asks before it stores its token as plain text in its folder. That folder is the volume of this container; without the file there is no sign-in here." >&2
            devcontainer exec --workspace-folder "$workspace" "$AGENT_BIN" login --device-code || {
                echo "❌ The sign-in did not finish." >&2
                exit 3
            }
        else
            echo "ℹ️  ${AGENT_LABEL} is not signed in inside this dev container: it asks you now, and the sign-in stays in the volume of this container." >&2
        fi
    fi

    exec "${exec_cmd[@]}"
}
