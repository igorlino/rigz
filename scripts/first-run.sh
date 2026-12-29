#!/usr/bin/env bash
# scripts/first-run.sh: a real first run of rigz on a new machine, for a CI runner or a throwaway
# container. It changes the machine: never run it on the computer of a person.
#
# The bootstrap installs Homebrew, the prerequisites and what rigz setup installs; rigz doctor must
# then find no fault. A step that waits for a person (a name for git, a sign-in) is no fault, so
# doctor may end with 3. The binary under test is the rigz that is first on PATH.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${CI:-}" != true && "${RIGZ_FIRST_RUN:-}" != 1 ]]; then
    echo "first-run: this changes the machine. It runs in CI, or with RIGZ_FIRST_RUN=1 in a throwaway container." >&2
    exit 4
fi
command -v rigz >/dev/null || { echo "first-run: put the rigz under test on PATH first." >&2; exit 1; }

/bin/bash "$ROOT/bootstrap/bootstrap.sh" </dev/null

# What a new login shell would have: Homebrew, and the folder of the shims.
for brew in /home/linuxbrew/.linuxbrew/bin/brew /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$brew" ]]; then eval "$("$brew" shellenv)"; break; fi
done
export PATH="$HOME/.local/bin:$PATH" RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"

rc=0
out="$(rigz doctor 2>&1)" || rc=$?
printf '%s\n' "$out"
if [[ "$rc" -ne 0 && "$rc" -ne 3 ]] || grep -q '^  ❌' <<<"$out"; then
    echo "first-run: rigz doctor found a fault after rigz setup (exit $rc): the two must agree." >&2
    exit 1
fi
echo "first-run: ok (rigz doctor ended with $rc)"
