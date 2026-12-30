#!/usr/bin/env bash
# Tests for the dev container tier of the launchers (modules/ai-launchers/lib/devcontainer-tier.sh,
# rigz ai <agent> -s devcontainer). devcontainer and docker are stubs that record their
# arguments, so no container is built.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
# Without this the script finds the Homebrew of the machine.
export RIGZ_BREW_PLACES=

passed=0
failed=0
assert_eq() {
    if [[ "$2" == "$3" ]]; then (( ++passed )); printf "  ✔ %s\n" "$1"
    else (( ++failed )); printf "  ✖ %s\n    expected: %s\n    actual:   %s\n" "$1" "$2" "$3" >&2; fi
}
assert_contains() {
    if [[ "$3" == *"$2"* ]]; then (( ++passed )); printf "  ✔ %s\n" "$1"
    else (( ++failed )); printf "  ✖ %s\n    missing: %s\n    in:      %s\n" "$1" "$2" "$3" >&2; fi
}
assert_not_contains() {
    if [[ "$3" != *"$2"* ]]; then (( ++passed )); printf "  ✔ %s\n" "$1"
    else (( ++failed )); printf "  ✖ %s\n    unexpected: %s\n    in:         %s\n" "$1" "$2" "$3" >&2; fi
}

TMP_DIR="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP_DIR"' EXIT
export HOME="$TMP_DIR/home"
STUBS="$TMP_DIR/stubs"; LOG="$TMP_DIR/calls.log"
mkdir -p "$HOME" "$STUBS" "$TMP_DIR/proj/.devcontainer" "$TMP_DIR/proj/src/deep" "$TMP_DIR/none" "$TMP_DIR/named/.devcontainer/a"
echo '{"image":"x"}' > "$TMP_DIR/proj/.devcontainer/devcontainer.json"
echo '{"image":"x"}' > "$TMP_DIR/named/.devcontainer/a/devcontainer.json"

# The stub of the dev container CLI. STUB_UP is the exit code of up, STUB_VOLUME says whether the
# container has the folder of the Feature, STUB_AGENT whether the agent is installed, and
# STUB_SIGNED whether it is signed in.
cat > "$STUBS/devcontainer" <<'EOF_STUB'
#!/usr/bin/env bash
printf 'devcontainer' >> "$STUB_LOG"; printf ' [%s]' "$@" >> "$STUB_LOG"; printf '\n' >> "$STUB_LOG"
case "$1" in
    up) echo "build log line" >&2; [[ -n "${STUB_UP_WAIT:-}" ]] && sleep "$STUB_UP_WAIT"; exit "${STUB_UP:-0}" ;;
    exec)
        shift 3
        case "$1 ${2:-} ${3:-}" in
            "test -d "*) [[ "${STUB_VOLUME:-1}" == 1 ]]; exit ;;
            "sh -c grep"*) [[ "${STUB_SIGNED:-1}" == 1 ]]; exit ;;
            "sh -c "*) [[ "${STUB_AGENT:-1}" == 1 ]]; exit ;;
            "claude auth status") printf '{\n  "loggedIn": %s\n}\n' "$([[ "${STUB_SIGNED:-1}" == 1 ]] && echo true || echo false)"; exit 0 ;;
            "codex login status" | "agy login --status") [[ "${STUB_SIGNED:-1}" == 1 ]]; exit ;;
        esac
        echo "agent ran: $*"
        ;;
esac
EOF_STUB
printf '#!/usr/bin/env bash\nexit "${STUB_DOCKER:-0}"\n' > "$STUBS/docker"
chmod +x "$STUBS/devcontainer" "$STUBS/docker"
export STUB_LOG="$LOG"

run() { # run <folder> <agent> <args...>: sets out and rc; no terminal
    local dir="$1" agent="$2"; shift 2
    : > "$LOG"
    out="$(cd "$dir" && PATH="$STUBS:$PATH" bash "$REPO_ROOT/modules/ai-launchers/$agent.sh" "$@" 2>&1 </dev/null)" && rc=0 || rc=$?
}
# A PATH with the tools of the system and no dev container CLI.
BARE="$TMP_DIR/bare"; mkdir -p "$BARE"
for t in jq dirname mktemp tail rm cat cksum tr mkdir sleep; do ln -s "$(command -v "$t")" "$BARE/$t"; done

echo "what would run"
run "$TMP_DIR/proj/src/deep" claude -s devcontainer -n -- -p hi
assert_eq "a dry run ends with 0" 0 "$rc"
assert_contains "the project is the folder above that has the file" "devcontainer up --workspace-folder $TMP_DIR/proj --additional-features" "$out"
assert_contains "the Feature of the sign-in is added" "ghcr.io/igorlino/rigz/rigz-agents:0" "$out"
assert_contains "the agent starts in the container" "devcontainer exec --workspace-folder $TMP_DIR/proj claude -p hi" "$out"
assert_eq "a dry run starts nothing" "" "$(cat "$LOG")"
run "$TMP_DIR/proj" codex -s devcontainer -P read-only --rebuild -n
assert_contains "--rebuild removes the container" "--remove-existing-container" "$out"
assert_contains "the profile of Codex is passed" "codex -s read-only" "$out"
RIGZ_DC_FEATURE=./mine run "$TMP_DIR/proj" copilot -s devcontainer -n
assert_contains "RIGZ_DC_FEATURE names another Feature" '\"./mine\"' "$out"

echo "what it refuses"
run "$TMP_DIR/proj" claude -s devcontainer -d "$TMP_DIR/none" -n
assert_eq "an extra folder: exit 2" 2 "$rc"
run "$TMP_DIR/proj" claude -s devcontainer -P read-only -n
assert_eq "a profile for another agent: exit 2" 2 "$rc"
run "$TMP_DIR/proj" claude -s seatbelt --rebuild -n
assert_eq "--rebuild with another tier: exit 2" 2 "$rc"
run "$TMP_DIR/none" claude -s devcontainer -n
assert_eq "no devcontainer.json: exit 4" 4 "$rc"
assert_contains "it names the command that prints the lines" "rigz tool devcontainer -s" "$out"
run "$TMP_DIR/named" claude -s devcontainer -n
assert_eq "only named configurations: exit 4" 4 "$rc"
assert_contains "it says that it does not choose" "does not choose between them" "$out"

echo "the start"
out="$(cd "$TMP_DIR/proj" && PATH="$BARE:/usr/bin:/bin" bash "$REPO_ROOT/modules/ai-launchers/claude.sh" -s devcontainer 2>&1 </dev/null)" && rc=0 || rc=$?
assert_eq "no dev container CLI: exit 3" 3 "$rc"
assert_contains "it names the install" "rigz tool devcontainer -i" "$out"
STUB_DOCKER=1 run "$TMP_DIR/proj" claude -s devcontainer
assert_eq "Docker does not answer: exit 3" 3 "$rc"
STUB_UP=1 run "$TMP_DIR/proj" claude -s devcontainer
assert_eq "the container does not start: exit 1" 1 "$rc"
assert_contains "the log of the build is shown" "build log line" "$out"
STUB_VOLUME=0 run "$TMP_DIR/proj" claude -s devcontainer
assert_eq "a container without the Feature: exit 4" 4 "$rc"
assert_contains "it names the rebuild" "rigz ai claude -s devcontainer --rebuild" "$out"
STUB_AGENT=0 run "$TMP_DIR/proj" claude -s devcontainer
assert_eq "the agent is not in the container: exit 3" 3 "$rc"
STUB_SIGNED=0 run "$TMP_DIR/proj" claude -s devcontainer -- -p hi
assert_eq "not signed in and no terminal: exit 3" 3 "$rc"
assert_contains "it names the command for a person" "dc-claude" "$out"
assert_not_contains "the agent did not start" "agent ran" "$out"
STUB_SIGNED=0 run "$TMP_DIR/proj" codex -s devcontainer
assert_eq "Codex, not signed in and no terminal: exit 3" 3 "$rc"
assert_not_contains "no sign-in starts without a terminal" "[login] [--device-auth]" "$(cat "$LOG")"
STUB_SIGNED=0 run "$TMP_DIR/proj" agy -s devcontainer
assert_eq "Antigravity, not signed in and no terminal: exit 3" 3 "$rc"
assert_not_contains "its sign-in does not start either" "[login] [--no-browser]" "$(cat "$LOG")"
run "$TMP_DIR/proj" agy -s devcontainer -- -p hi
assert_contains "Antigravity runs when it is signed in" "agent ran: agy -p hi" "$out"
assert_contains "its folder in the container is the one of agy" "[test] [-d] [/var/lib/rigz-agents/agy]" "$(cat "$LOG")"

ANTHROPIC_API_KEY=host-key GH_TOKEN=host-token run "$TMP_DIR/proj" claude -s devcontainer -- -p hi
assert_eq "signed in: the agent runs" 0 "$rc"
assert_contains "the agent got its arguments" "agent ran: claude -p hi" "$out"
assert_not_contains "the log of a good build is not shown" "build log line" "$out"
assert_contains "it says that the container is no boundary" "no boundary" "$out"
assert_not_contains "no variable of the host is passed to the container" "remote-env" "$(cat "$LOG")"
run "$TMP_DIR/proj" copilot -s devcontainer
assert_eq "Copilot runs when its file has a token" 0 "$rc"
STUB_SIGNED=0 run "$TMP_DIR/proj" copilot -s devcontainer
assert_eq "Copilot, not signed in and no terminal: exit 3" 3 "$rc"
assert_not_contains "its sign-in does not start either" "[login] [--device-code]" "$(cat "$LOG")"

echo "two launches at one time"
# The first holds the start for two seconds; the second waits, and the two starts do not overlap.
(cd "$TMP_DIR/proj" && STUB_UP_WAIT=2 PATH="$STUBS:$PATH" bash "$REPO_ROOT/modules/ai-launchers/claude.sh" -s devcontainer >/dev/null 2>&1 </dev/null) &
first=$!
sleep 1
out="$(cd "$TMP_DIR/proj" && PATH="$STUBS:$PATH" bash "$REPO_ROOT/modules/ai-launchers/claude.sh" -s devcontainer 2>&1 </dev/null)" && rc=0 || rc=$?
wait "$first" || true
assert_eq "the second launch runs after the first" 0 "$rc"
assert_contains "it says that it waits" "Another launch starts this dev container" "$out"
assert_eq "no lock is left" "" "$(ls "$HOME/.local/state/rigz/dc-locks" 2>/dev/null)"
mkdir -p "$HOME/.local/state/rigz/dc-locks/$(printf '%s' "$TMP_DIR/proj" | cksum | tr -d ' \t').lock"
echo 999999 > "$HOME/.local/state/rigz/dc-locks/$(printf '%s' "$TMP_DIR/proj" | cksum | tr -d ' \t').lock/pid"
run "$TMP_DIR/proj" claude -s devcontainer
assert_eq "a lock of a process that is gone is taken over" 0 "$rc"
STUB_UP=1 run "$TMP_DIR/proj" claude -s devcontainer
assert_eq "a failed start leaves no lock" "" "$(ls "$HOME/.local/state/rigz/dc-locks" 2>/dev/null)"

echo "the shims"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"
assert_eq "dc-claude runs the tier" 'exec rigz ai claude -r -s devcontainer "$@"' "$(shell_shim_body dc-claude | tail -n 1)"
assert_eq "dc-antigravity runs agy" 'exec rigz ai agy -r -s devcontainer "$@"' "$(shell_shim_body dc-antigravity | tail -n 1)"
assert_eq "every agent has the shim" "dc-claude dc-agy dc-antigravity dc-codex dc-copilot " "$(shell_shim_names | grep '^dc-' | tr '\n' ' ')"

printf "\n%d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
