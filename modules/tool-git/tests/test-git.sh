#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"

passed=0
failed=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        passed=$((passed + 1))
        printf "  ✔ %s\n" "$desc"
    else
        failed=$((failed + 1))
        printf "  ✖ %s\n    expected: '%s'\n    actual:   '%s'\n" "$desc" "$expected" "$actual" >&2
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        passed=$((passed + 1))
        printf "  ✔ %s\n" "$desc"
    else
        failed=$((failed + 1))
        printf "  ✖ %s\n    expected to contain: '%s'\n    actual:              '%s'\n" "$desc" "$needle" "$haystack" >&2
    fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Running tool git exec / isolation unit tests..."

# 1. Missing arguments fail with informative error
rc=0
err_exec="$(bash "$REPO_ROOT/modules/tool-git/git.sh" exec 2>&1)" || rc=$?
assert_eq "git exec without args exits 1" "1" "$rc"
assert_contains "git exec without args complains" "Missing git command for exec" "$err_exec"

rc=0
err_clone="$(bash "$REPO_ROOT/modules/tool-git/git.sh" clone 2>&1)" || rc=$?
assert_eq "git clone without args exits 1" "1" "$rc"
assert_contains "git clone without args complains" "Missing repository URL" "$err_clone"

rc=0
err_flag="$(bash "$REPO_ROOT/modules/tool-git/git.sh" -x 2>&1)" || rc=$?
assert_eq "git -x without args exits 1" "1" "$rc"
assert_contains "git -x without args complains" "Missing git command for -x" "$err_flag"

# 2. Outside a git repository: summary/check falls back, but exec works
EMPTY_DIR="$TMP_DIR/empty"
mkdir -p "$EMPTY_DIR"

rc=0
out_ver="$(cd "$EMPTY_DIR" && bash "$REPO_ROOT/modules/tool-git/git.sh" exec version 2>&1)" || rc=$?
assert_eq "git exec works outside repo" "0" "$rc"
assert_contains "git exec outputs version" "git version" "$out_ver"

# 3. Environment isolation: global config ignored, credential.helper empty
FAKE_GLOBAL="$TMP_DIR/fake_global_config"
git config -f "$FAKE_GLOBAL" custom.test.val "leaked_global"

out_config="$(GIT_CONFIG_GLOBAL="$FAKE_GLOBAL" bash "$REPO_ROOT/modules/tool-git/git.sh" exec config --list 2>&1)"
if [[ "$out_config" == *"leaked_global"* ]]; then
    failed=$((failed + 1))
    printf "  ✖ git exec should not read global config, but leaked_global was present\n" >&2
else
    passed=$((passed + 1))
    printf "  ✔ git exec ignores global gitconfig\n"
fi

assert_contains "credential.helper is set to empty" "credential.helper=" "$out_config"

# 4. -x, -x --, and run alias behave identically
out_flag="$(bash "$REPO_ROOT/modules/tool-git/git.sh" -x version 2>&1)"
assert_contains "git -x works" "git version" "$out_flag"

out_flag_sep="$(bash "$REPO_ROOT/modules/tool-git/git.sh" -x -- version 2>&1)"
assert_contains "git -x -- strips leading separator and works" "git version" "$out_flag_sep"

out_leading_sep="$(bash "$REPO_ROOT/modules/tool-git/git.sh" -- -x version 2>&1)"
assert_contains "git -- -x strips leading separator before -x and works" "git version" "$out_leading_sep"

out_run="$(bash "$REPO_ROOT/modules/tool-git/git.sh" run version 2>&1)"
assert_contains "git run works" "git version" "$out_run"

# 5. Isolated commit ALWAYS prompts for identity (Option 1: last commit, Option 2: local, Option 3: custom) + save prompt
COMMIT_REPO="$TMP_DIR/commit_repo"
mkdir -p "$COMMIT_REPO"
git -C "$COMMIT_REPO" init -q
git -C "$COMMIT_REPO" -c user.name="Last Author" -c user.email="last@example.com" commit --allow-empty -m "initial" -q

# When local config is not set -> Option 2 is hidden; Option 3 validates user & email (re-prompts on invalid) and saves to --local (y)
out_opt3="$(printf '3\n   \n  Custom Dev  \nnot-an-email\ncustom@example.com\ny\n' | bash "$REPO_ROOT/modules/tool-git/git.sh" -x -C "$COMMIT_REPO" commit --allow-empty -m "second" 2>&1)"
assert_contains "prompt shows option 1 (last commit)" "1) Reuse 'Last Author <last@example.com>' from last commit" "$out_opt3"
if [[ "$out_opt3" == *"from local"* ]]; then
    failed=$((failed + 1))
    printf "  ✖ prompt should hide option 2 when no local identity exists\n" >&2
else
    passed=$((passed + 1))
    printf "  ✔ prompt hides option 2 when no local identity exists\n"
fi
assert_contains "prompt shows option 3 (custom)" "3) Provide user and email" "$out_opt3"
assert_contains "invalid empty user triggers error and re-prompt" "Invalid user" "$out_opt3"
assert_contains "invalid email triggers error and re-prompt" "Invalid email (expected name@domain.tld)" "$out_opt3"
assert_eq "option 3 commits with trimmed custom identity" "Custom Dev <custom@example.com>" "$(git -C "$COMMIT_REPO" log -1 --format='%an <%ae>')"
assert_eq "option 3 with y saves user.name to local config" "Custom Dev" "$(git -C "$COMMIT_REPO" config --local --get user.name)"

# Set a distinct last commit vs local config to verify both Option 1 and Option 2 show actual name & email
git -C "$COMMIT_REPO" -c user.name="Other Author" -c user.email="other@example.com" commit --allow-empty -m "third" -q

# Option 1 + decline saving to --local (n): overrides local config for this commit without overwriting .git/config
out_opt1="$(printf '1\nn\n' | bash "$REPO_ROOT/modules/tool-git/git.sh" -x -C "$COMMIT_REPO" commit --allow-empty -m "fourth" 2>&1)"
assert_contains "prompt shows option 1 with actual name and email" "1) Reuse 'Other Author <other@example.com>' from last commit" "$out_opt1"
assert_contains "prompt shows option 2 with actual local name and email" "2) Reuse 'Custom Dev <custom@example.com>' from local" "$out_opt1"
assert_eq "option 1 commits with last commit author" "Other Author <other@example.com>" "$(git -C "$COMMIT_REPO" log -1 --format='%an <%ae>')"
assert_eq "declining save preserves local config" "Custom Dev" "$(git -C "$COMMIT_REPO" config --local --get user.name)"

# Option 2: reuse local identity (also tested under /bin/bash 3.2 without -C)
(cd "$COMMIT_REPO" && printf '2\n' | /bin/bash "$REPO_ROOT/modules/tool-git/git.sh" -x commit --allow-empty -m "fifth") >/dev/null 2>&1
assert_eq "option 2 commits with local identity" "Custom Dev <custom@example.com>" "$(git -C "$COMMIT_REPO" log -1 --format='%an <%ae>')"

# -g on WSL: the Windows 1Password agent is only reachable through ssh.exe, so the Linux
# IdentityAgent block (written by earlier runs) is removed and core.sshCommand=ssh.exe is set.
WSL_HOME="$TMP_DIR/wsl-home"; WSL_BIN="$TMP_DIR/wsl-bin"
mkdir -p "$WSL_HOME/.ssh" "$WSL_BIN"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WSL_BIN/ssh.exe"; chmod +x "$WSL_BIN/ssh.exe"
cat > "$WSL_HOME/.ssh/config" <<'EOF'
Host work
  User git

# 1Password SSH Agent (managed by toolz / 2BUA8C4S2C.com.1password)
Host *
  IdentityAgent "~/.1password/agent.sock"
EOF
wsl_env=(env HOME="$WSL_HOME" GIT_CONFIG_GLOBAL="$WSL_HOME/.gitconfig" RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1 PATH="$WSL_BIN:$PATH")
out_wsl="$("${wsl_env[@]}" bash "$REPO_ROOT/modules/tool-git/git.sh" -g 2>&1)" || true
assert_contains "-g on WSL removes the unreachable Linux IdentityAgent" "Removed the Linux 1Password IdentityAgent" "$out_wsl"
assert_eq "-g on WSL keeps other ~/.ssh/config hosts and drops the agent block" "Host work|  User git|" "$(tr '\n' '|' < "$WSL_HOME/.ssh/config")"
assert_eq "-g on WSL sets core.sshCommand=ssh.exe" "ssh.exe" "$(GIT_CONFIG_GLOBAL="$WSL_HOME/.gitconfig" git config --global --get core.sshCommand)"
"${wsl_env[@]}" bash "$REPO_ROOT/modules/tool-git/git.sh" -g >/dev/null 2>&1 || true
assert_eq "-g on WSL is idempotent" "Host work|  User git|" "$(tr '\n' '|' < "$WSL_HOME/.ssh/config")"
out_wsl_chk="$("${wsl_env[@]}" bash "$REPO_ROOT/modules/tool-git/git.sh" -c 2>&1)" || true
assert_contains "-c on WSL reports ssh.exe as the git SSH command" "core.sshCommand:        ssh.exe" "$out_wsl_chk"

# --fix-author: last N commits take the identity of the commit before them
FIX_REPO="$TMP_DIR/fix-repo"
git init -q "$FIX_REPO"
git -C "$FIX_REPO" -c user.name="Good Dev" -c user.email="good@example.com" commit --allow-empty -m "base" -q
git -C "$FIX_REPO" -c user.name="Bad Dev" -c user.email="bad@example.com" commit --allow-empty -m "one" -q
git -C "$FIX_REPO" -c user.name="Bad Dev" -c user.email="bad@example.com" commit --allow-empty -m "two" -q
out_fix="$(cd "$FIX_REPO" && bash "$REPO_ROOT/modules/tool-git/git.sh" -a 2 2>&1)"
assert_contains "fix-author announces target identity" "'Good Dev <good@example.com>'" "$out_fix"
assert_eq "fix-author rewrites author of rewritten commits" "Good Dev <good@example.com>|Good Dev <good@example.com>" \
    "$(git -C "$FIX_REPO" log -2 --format='%an <%ae>' | paste -sd'|' -)"
assert_eq "fix-author rewrites committer too" "good@example.com" "$(git -C "$FIX_REPO" log -1 --format='%ce')"
assert_eq "fix-author keeps commit messages" "two|one|base" "$(git -C "$FIX_REPO" log --format='%s' | paste -sd'|' -)"
rc=0
(cd "$FIX_REPO" && bash "$REPO_ROOT/modules/tool-git/git.sh" -a 3 >/dev/null 2>&1) || rc=$?
assert_eq "fix-author fails when no commit precedes the range" "1" "$rc"
rc=0
(cd "$FIX_REPO" && bash "$REPO_ROOT/modules/tool-git/git.sh" -a x >/dev/null 2>&1) || rc=$?
assert_eq "fix-author rejects non-numeric count with exit 2" "2" "$rc"

echo
if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
