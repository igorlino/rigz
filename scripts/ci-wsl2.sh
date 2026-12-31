#!/usr/bin/env bash
# Runs inside the WSL2 distribution of the Windows runner: .github/workflows/ci.yml, jobs wsl2-checks
# and wsl2.
# Installs the tools, proves that this is WSL2 with a reachable Windows host, then runs the
# shell tests. The distribution has no Go: the job builds the Linux binary on
# the runner, into the checkout, before it starts this script. $1 is the checkout on the Windows disk (/mnt/<drive>/...).
# Not a command of rigz. Starts as root in a distribution that the job throws away: root installs
# the tools, then the script runs itself again as a plain user for the checks, because a
# workstation runs them as one and some cases cannot hold for root.
#
# Usage: ci-wsl2.sh <checkout>               the checks
#        ci-wsl2.sh --first-run <checkout>   a real first run: the bootstrap, rigz setup, rigz doctor
# The first run has a job and so a distribution of its own: it installs Homebrew, and no shell
# test may find the Homebrew of the machine.
set -euo pipefail

# copy_checkout <checkout> <folder>: the work is done on the Linux disk, as the plain user. git
# and file modes are slow and different on /mnt.
copy_checkout() {
    id ci >/dev/null 2>&1 || useradd -m -s /bin/bash ci
    rm -rf "$2"
    cp -R "$1" "$2"
    chown -R ci:ci "$2"
}

if [[ "${1:-}" == --first-run ]]; then
    repo="${2:?usage: ci-wsl2.sh --first-run <checkout>}"
    work=/home/ci/first-run
    copy_checkout "$repo" "$work"
    # The user that a person makes at the first start of a distribution may use sudo, with a
    # password. This one is asked for none, as the user of the first-run job on Ubuntu: the run has
    # no terminal.
    echo 'ci ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ci
    chmod 440 /etc/sudoers.d/ci
    # The binary under test, first on PATH: the bootstrap then installs no rigz from Homebrew.
    install -m 755 "$work/rigz" /usr/local/bin/rigz
    exec runuser -u ci -- env RIGZ_FIRST_RUN=1 RIGZ_FIRST_RUN_HOST="windows desktop" bash "$work/scripts/first-run.sh"
fi

if [[ "${1:-}" == --checks ]]; then
    work="${2:?usage: ci-wsl2.sh --checks <folder>}"
    cd "$work"
    # A script of rigz takes these two paths from its caller; here this script is the caller.
    export RIGZ_ROOT="$PWD" RIGZ_LIB="$PWD/lib"
    git config --global --add safe.directory "$work"
    echo "== WSL2 and the Windows host, as $(id -un)"
    # shellcheck source=lib/common.sh
    source lib/common.sh
    failed=0
    check() { # check <description> <command...>
        local what="$1" out
        shift
        if out="$("$@" 2>&1)"; then
            printf '  ✔ %s: %s\n' "$what" "$out"
        else
            printf '  ✖ %s: %s\n' "$what" "$out" >&2
            failed=1
        fi
    }
    check "the system is linux" test "$(platform_os)" = linux
    check "this is WSL" platform_is_wsl
    check "the Windows user folder is found" resolve_win_home
    check "winget.exe is found" find_winget_bin
    check "cmd.exe is found in System32" win_system32_bin cmd.exe
    check "PowerShell runs and its output has no carriage return" test "$(run_pwsh 'Write-Output ok')" = ok
    check "a Linux path becomes a Windows path" test "$(win_exe_arg /mnt/c/Windows/System32/cmd.exe)" = 'C:\Windows\System32\cmd.exe'
    # The binary that the runner built, against the real Windows host: the catalog, and the state
    # of the Windows apps as the backend finds it.
    check "the binary of the runner is there" test -x ./rigz
    check "the app catalog is valid" ./rigz apps validate
    check "rigz reads the state of the apps of the Windows host" bash -c './rigz apps list -j 2>/dev/null | jq -e -r ".summary.total"'

    # No lint here: it reads the same files with the same pinned ShellCheck as the check job on
    # Ubuntu, and asks nothing about the system. ShellCheck is installed for the test of the lint.
    echo "== what the tests run on"
    echo "  processors: $(getconf _NPROCESSORS_ONLN 2>/dev/null || echo "?"), folders on PATH: $(tr ':' '\n' <<<"$PATH" | grep -c .), of them on the Windows disk: $(tr ':' '\n' <<<"$PATH" | grep -c '^/mnt/' || true)"

    echo "== tests"
    bash scripts/sh-tests.sh -q || failed=1
    exit "$failed"
fi

repo="${1:?usage: ci-wsl2.sh <checkout>}"

# renovate: datasource=github-releases depName=koalaman/shellcheck
SHELLCHECK_VERSION=v0.12.0
# The hash of the linux.x86_64 archive of that version: change both together.
SHELLCHECK_SHA256=28827970d4166f58329182a0593f506ea54b40e34f18414ff43392baff9dc754
# renovate: datasource=github-releases depName=rvben/rumdl extractVersion=^v(?<version>.+)$
RUMDL_VERSION=0.4.4
# The hash of the manylinux_2_28_x86_64 wheel of that version on PyPI: change both together.
RUMDL_SHA256=b5459b4d1bfafd57178bd1d2d2c9b839b13c0d5d4fb199d83008e137539105fd

echo "== tools"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null
apt-get install -y -qq git jq curl xz-utils ca-certificates bsdextrautils python3-pip >/dev/null
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/shellcheck.tar.xz" "https://github.com/koalaman/shellcheck/releases/download/${SHELLCHECK_VERSION}/shellcheck-${SHELLCHECK_VERSION}.linux.x86_64.tar.xz"
echo "${SHELLCHECK_SHA256}  $tmp/shellcheck.tar.xz" | sha256sum -c -
tar -xJf "$tmp/shellcheck.tar.xz" -C "$tmp"
install -m 755 "$tmp/shellcheck-${SHELLCHECK_VERSION}/shellcheck" /usr/local/bin/shellcheck
echo "rumdl==${RUMDL_VERSION} --hash=sha256:${RUMDL_SHA256}" > "$tmp/requirements.txt"
pip install -q --break-system-packages --only-binary=:all: --require-hashes -r "$tmp/requirements.txt"
shellcheck --version | sed -n 2p
rumdl --version

work=/home/ci/work
copy_checkout "$repo" "$work"
exec runuser -u ci -- bash "$work/scripts/ci-wsl2.sh" --checks "$work"
