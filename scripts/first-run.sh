#!/usr/bin/env bash
# scripts/first-run.sh: a real first run of rigz on a new machine, for a CI runner or a throwaway
# container. It changes the machine: never run it on the computer of a person.
#
# The bootstrap installs Homebrew, the prerequisites and what rigz setup installs; rigz doctor must
# then find no fault. A step that waits for a person (a name for git, a sign-in) is no fault, so
# doctor may end with 3. The binary under test is the rigz that is first on PATH.
#
# RIGZ_FIRST_RUN_HOST names what the machine of the run has, as `host` of a manifest names it:
# "desktop" under a virtual display, "windows desktop" in WSL2. The run then fails when rigz
# leaves a module out for the lack of one of them: the probe did not see the machine.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${CI:-}" != true && "${RIGZ_FIRST_RUN:-}" != 1 ]]; then
    echo "first-run: this changes the machine. It runs in CI, or with RIGZ_FIRST_RUN=1 in a throwaway container." >&2
    exit 4
fi
command -v rigz >/dev/null || { echo "first-run: put the rigz under test on PATH first." >&2; exit 1; }

# The rigz under test reads its modules from this checkout, and a command as root from a checkout
# waits for a person at a terminal. The run has none, and the checkout is the thing under test on
# a machine that is thrown away: the run says that it trusts it. An installed rigz asks no such
# question, so this is what a person gets.
export RIGZ_ELEVATION_APPROVED=1

/bin/bash "$ROOT/bootstrap/bootstrap.sh" </dev/null

# What a new login shell would have: Homebrew, and the folder of the shims.
for brew in /home/linuxbrew/.linuxbrew/bin/brew /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$brew" ]]; then eval "$("$brew" shellenv)"; break; fi
done
export PATH="$HOME/.local/bin:$PATH" RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

# The exit code of rigz doctor is the judge, and its text is not read: a check hook that failed
# ends the run with 1, whatever else is printed. A hook can print a ❌ of its own below a step
# that waits for a person, and that is no fault.
rc=0
rigz doctor 2>&1 || rc=$?
if [[ "$rc" -ne 0 && "$rc" -ne 3 ]]; then
    echo "first-run: rigz doctor found a fault after rigz setup (exit $rc): the two must agree." >&2
    exit 1
fi
for need in ${RIGZ_FIRST_RUN_HOST:-}; do
    case "$need" in
        windows) lack='needs a Windows host' ;;
        desktop) lack='needs a desktop' ;;
        *)
            echo "first-run: RIGZ_FIRST_RUN_HOST holds $need, which is not windows or desktop." >&2
            exit 2
            ;;
    esac
    # rigz doctor does not name a module that it leaves out; rigz module list does.
    if left="$(rigz module list 2>&1 | grep "disabled: $lack")"; then
        printf '%s\n' "$left"
        echo "first-run: this machine has what \"$need\" asks for, and rigz leaves these modules out." >&2
        exit 1
    fi
done
echo "first-run: ok (rigz doctor ended with $rc)"
