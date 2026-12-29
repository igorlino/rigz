#!/usr/bin/env bash
# bootstrap/bootstrap.sh in a dry run: it installs rigz from the formula after the step that
# trusts this one formula, it leaves a binary of the developer alone, and a copy that was
# downloaded alone does not point rigz at the folder of the download.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

# shellcheck source=lib/platform.sh
source "$ROOT/lib/platform.sh"
if ! platform_is_macos; then
    echo "  - bootstrap tests: skipped, needs macOS"
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/bin" "$tmp/alone/dl"
# A brew that has every formula except rigz, and changes nothing. The bootstrap takes the brew
# of the machine when there is one; it only lists with it, and a dry run installs nothing.
cat > "$tmp/bin/brew" <<'STUB'
#!/bin/bash
case "$1 $2" in
    "list --formula") [ "$3" != rigz ] ;;
    "list --cask") exit 0 ;;
    "shellenv "*) exit 0 ;;
    "trust --help") exit 0 ;;
    *) exit 0 ;;
esac
STUB
chmod +x "$tmp/bin/brew"
base_path="$tmp/bin:/usr/bin:/bin:/usr/sbin:/sbin"

out="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"brew trust --formula igorlino/tap/rigz"*"brew install igorlino/tap/rigz"* \
    && "$out" == *"brew trust --formula igorlino/tap/rigz && brew install igorlino/tap/rigz"*"then run: rigz setup"* && ! -e "$tmp/home/.zprofile" ]]; then
    ok "1. the bootstrap trusts the one formula, then installs rigz from it; a dry run changes nothing"
else
    bad "1. install of rigz" "rc=$rc $out"
fi

# A binary of the developer on PATH: not replaced, and setup runs with it.
printf '#!/bin/bash\necho "stub-rigz $* root=${RIGZ_ROOT:-none}"\n' > "$tmp/bin/rigz"
chmod +x "$tmp/bin/rigz"
out="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"rigz ($tmp/bin/rigz, not from Homebrew)"* && "$out" != *"install igorlino/tap/rigz"* && "$out" == *"[dry-run] rigz setup"* ]]; then
    ok "2. a rigz that is on PATH already is not replaced"
else
    bad "2. own binary" "rc=$rc $out"
fi

# The script alone, as a release gives it: no RIGZ_ROOT for the commands it starts.
cp "$ROOT/bootstrap/bootstrap.sh" "$tmp/alone/dl/bootstrap.sh"
sed -i '' 's/^    run rigz setup$/    rigz setup/' "$tmp/alone/dl/bootstrap.sh"
out="$(env -u RIGZ_ROOT -u RIGZ_LIB HOME="$tmp/home" PATH="$base_path" /bin/bash "$tmp/alone/dl/bootstrap.sh" -n 2>&1)" && rc=0 || rc=$?
# The same script in a checkout: it has modules/ and lib/ beside its folder.
mkdir -p "$tmp/co/bootstrap" "$tmp/co/modules" "$tmp/co/lib"
cp "$tmp/alone/dl/bootstrap.sh" "$tmp/co/bootstrap/bootstrap.sh"
in_checkout="$(env -u RIGZ_ROOT -u RIGZ_LIB HOME="$tmp/home" PATH="$base_path" /bin/bash "$tmp/co/bootstrap/bootstrap.sh" -n 2>&1)" || true
if [[ "$rc" -eq 0 && "$out" == *"stub-rigz setup root=none"* && "$in_checkout" == *"stub-rigz setup root=$tmp/co"* ]]; then
    ok "3. a bootstrap that was downloaded alone sets no RIGZ_ROOT; one in a checkout sets it"
else
    bad "3. RIGZ_ROOT" "rc=$rc alone: $(grep stub-rigz <<<"$out" || true) | checkout: $(grep stub-rigz <<<"$in_checkout" || true)"
fi

printf "bootstrap tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
