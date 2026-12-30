#!/usr/bin/env bash
# Tests for `rigz tool devcontainer` (modules/tool-devcontainer/devcontainer.sh): the check of a
# devcontainer.json, the lines to add, and the install. brew and devcontainer are stubs, so
# nothing is installed and no container is built.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"
TOOL="$REPO_ROOT/modules/tool-devcontainer/devcontainer.sh"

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

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
BARE="$TMP_DIR/bare"; STUBS="$TMP_DIR/stubs"; mkdir -p "$BARE" "$STUBS" "$TMP_DIR/home"
# A PATH without brew and without devcontainer, but with the tools the script needs.
for t in jq dirname head paste cat; do ln -s "$(command -v "$t")" "$BARE/$t"; done
BARE_PATH="$BARE:/usr/bin:/bin"
export HOME="$TMP_DIR/home"
# Without this the script finds the Homebrew of the machine and installs for real.
export RIGZ_BREW_PLACES=

run() { # run <PATH> <args...>: sets out and rc
    local path="$1"; shift
    out="$(PATH="$path" "$TOOL" "$@" 2>&1)" && rc=0 || rc=$?
}
repo() { # repo <name> <content of devcontainer.json>: prints the folder
    mkdir -p "$TMP_DIR/$1/.devcontainer"
    printf '%s\n' "$2" > "$TMP_DIR/$1/.devcontainer/devcontainer.json"
    printf '%s\n' "$TMP_DIR/$1"
}

echo "check"
good="$(repo good '{"image":"x","features":{"ghcr.io/devcontainers/features/common-utils:2":{},"./rigz":{}},"remoteUser":"vscode"}')"
run "$BARE_PATH" -c "$good"
assert_eq "a user and the Feature: exit 0" 0 "$rc"
assert_contains "it names the user" "user: vscode" "$out"
assert_contains "it finds the Feature by its folder" "rigz Feature: ./rigz" "$out"
assert_not_contains "a pinned Feature is no warning" "no version" "$out"

run "$BARE_PATH" "$good"
assert_eq "the check is the default" 0 "$rc"

root="$(repo root '{"image":"x","remoteUser":"root"}')"
run "$BARE_PATH" -c "$root"
assert_eq "root as the user: exit 1" 1 "$rc"
assert_contains "it says that rigz does not run as root" "rigz does not run as root" "$out"
assert_contains "a missing Feature is a note" "the rigz Feature is not named" "$out"

reg="$(repo reg '{"image":"x","containerUser":"dev","features":{"ghcr.io/igorlino/rigz/rigz:1":{},"ghcr.io/devcontainers/features/node":{},"ghcr.io/x/y/z:latest":{}}}')"
run "$BARE_PATH" -c "$reg"
assert_eq "a note and a warning do not fail" 0 "$rc"
assert_contains "it finds the Feature of a registry" "rigz Feature: ghcr.io/igorlino/rigz/rigz:1" "$out"
assert_contains "containerUser counts as the user" "user: dev" "$out"
assert_contains "a Feature without a version is named" "ghcr.io/devcontainers/features/node" "$out"
assert_contains "a Feature at latest is named" "ghcr.io/x/y/z:latest" "$out"

other="$(repo other '{"image":"x","features":{"ghcr.io/a/b/notrigz:1":{}}}')"
run "$BARE_PATH" -c "$other"
assert_contains "another Feature whose name ends alike is not the rigz Feature" "the rigz Feature is not named" "$out"
assert_contains "no remoteUser is a note" "no remoteUser" "$out"
assert_eq "no remoteUser does not fail" 0 "$rc"

mkdir -p "$TMP_DIR/empty"
run "$BARE_PATH" -c "$TMP_DIR/empty"
assert_eq "no devcontainer.json: exit 4" 4 "$rc"
assert_contains "it says where it looked" "no devcontainer.json" "$out"

mkdir -p "$TMP_DIR/many/.devcontainer/api"
printf '{"remoteUser":"a"}\n' > "$TMP_DIR/many/.devcontainer.json"
printf '{"remoteUser":"root"}\n' > "$TMP_DIR/many/.devcontainer/api/devcontainer.json"
run "$BARE_PATH" -c "$TMP_DIR/many"
assert_eq "one bad file of several fails" 1 "$rc"
assert_contains "it checks the file in the root" "/many/.devcontainer.json" "$out"
assert_contains "it checks the file of a subfolder" "/many/.devcontainer/api/devcontainer.json" "$out"

out="$(cd "$good" && PATH="$BARE_PATH" "$TOOL" 2>&1)" && rc=0 || rc=$?
assert_eq "without a path it checks the current folder" 0 "$rc"
assert_contains "the current folder is the one of the person" "user: vscode" "$out"

echo "a file with comments"
jsonc="$(repo jsonc '{
  // the user
  "remoteUser": "vscode",
}')"
run "$BARE_PATH" -c "$jsonc"
assert_eq "comments without the CLI: exit 1" 1 "$rc"
assert_contains "it names the install of the CLI" "rigz tool devcontainer -i" "$out"

# Stub devcontainer: read-configuration prints what the CLI prints, or fails with STUB_RC.
cat > "$STUBS/devcontainer" <<'STUB'
#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && { echo "0.99.0"; exit 0; }
[[ "${STUB_RC:-0}" -eq 0 ]] || exit "$STUB_RC"
echo '{"configuration":{"remoteUser":"vscode","features":{"./rigz":{}}}}'
STUB
chmod +x "$STUBS/devcontainer"
run "$STUBS:$BARE_PATH" -c "$jsonc"
assert_eq "comments with the CLI: exit 0" 0 "$rc"
assert_contains "the CLI reads the file" "rigz Feature: ./rigz" "$out"
out="$(STUB_RC=1 PATH="$STUBS:$BARE_PATH" "$TOOL" -c "$jsonc" 2>&1)" && rc=0 || rc=$?
assert_eq "a file that the CLI refuses: exit 1" 1 "$rc"
assert_contains "it says that the file cannot be read" "cannot be read" "$out"

echo "snippet and usage"
run "$BARE_PATH" -s
assert_eq "the snippet: exit 0" 0 "$rc"
assert_contains "the snippet names a user" '"remoteUser": "vscode"' "$out"
assert_contains "the snippet names the Feature in its registry, with a version" '"ghcr.io/igorlino/rigz/rigz:0": {}' "$out"
run "$BARE_PATH" --nope
assert_eq "an unknown flag: exit 2" 2 "$rc"
run "$BARE_PATH" "$good" "$root"
assert_eq "two paths: exit 2" 2 "$rc"
run "$BARE_PATH" -h
assert_contains "the help names the exit codes" "Exit codes" "$out"

echo "install"
run "$STUBS:$BARE_PATH" -i
assert_contains "an installed CLI is left alone" "already installed: 0.99.0" "$out"
run "$BARE_PATH" -i
assert_eq "no Homebrew: exit 1" 1 "$rc"
assert_contains "no Homebrew: it names the other way" "npm install -g @devcontainers/cli" "$out"
# brew exits 0 and installs nothing: the result counts, not the exit code.
BREW="$TMP_DIR/brew"; mkdir -p "$BREW"
printf '#!/usr/bin/env bash\nexit 0\n' > "$BREW/brew"; chmod +x "$BREW/brew"
run "$BREW:$BARE_PATH" -i
assert_eq "brew installs nothing: exit 1" 1 "$rc"
assert_contains "brew installs nothing: it says so" "devcontainer is not on PATH" "$out"

printf "tool devcontainer tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
