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

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/bin" "$tmp/alone/dl"
# A brew that has every formula except rigz, and changes nothing. The bootstrap looks for brew
# in fixed places, whatever PATH is, so RIGZ_BREW_PLACES names the folder of this one: the brew
# of the machine would say that rigz is installed, on a machine where it is.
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
export RIGZ_BREW_PLACES="$tmp/bin"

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
# sed to a new file: the -i of BSD sed and that of GNU sed take different arguments.
sed 's/^    run rigz setup \$setup_words$/    rigz setup/' "$ROOT/bootstrap/bootstrap.sh" > "$tmp/alone/dl/bootstrap.sh"
grep -q '^    rigz setup$' "$tmp/alone/dl/bootstrap.sh" || bad "3. the test did not find the line of rigz setup"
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

# 4. Each system gets its own steps.
rm -f "$tmp/bin/rigz"
out="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n 2>&1)" && rc=0 || rc=$?
if platform_is_macos; then
    if [[ "$rc" -eq 0 && "$out" == *"Xcode Command Line Tools"* && "$out" == *"Brewfile.macos"* && "$out" == *"App Store"* && "$out" != *".profile"* ]]; then
        ok "4. on macOS: the Command Line Tools, the Brewfile of macOS, the steps of a Mac"
    else
        bad "4. macOS steps" "rc=$rc $out"
    fi
else
    if [[ "$rc" -eq 0 && "$out" == *"What Homebrew needs"* && "$out" == *"Brewfile.linux"* && "$out" == *"$tmp/home/.profile"* \
        && "$out" != *"--cask"* && "$out" != *"Xcode"* && "$out" != *"App Store"* && ! -e "$tmp/home/.profile" ]]; then
        ok "4. on Linux: what Homebrew needs, ~/.profile, the Brewfile of Linux, and no cask or step of a Mac"
    else
        bad "4. Linux steps" "rc=$rc $out"
    fi
fi

# 5. Words limit rigz setup to modules or groups, as a container needs it; a word that is no id
# is refused before any step.
printf '#!/bin/bash\necho "stub-rigz $*"\n' > "$tmp/bin/rigz"
chmod +x "$tmp/bin/rigz"
out="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n core tool-git 2>&1)" && rc=0 || rc=$?
bad_out="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n 'core;id' 2>&1)" && bad_rc=0 || bad_rc=$?
if [[ "$rc" -eq 0 && "$out" == *"[dry-run] rigz setup core tool-git"* && "$bad_rc" -eq 2 && "$bad_out" == *"Not a module or a group"* && "$bad_out" != *"==> [1/5]"* ]]; then
    ok "5. words go to rigz setup as modules, and a word that is no id is refused"
else
    bad "5. modules" "rc=$rc $(grep 'rigz setup' <<<"$out" || true) | bad_rc=$bad_rc $bad_out"
fi

# 6. An overlay is added before rigz setup, by rigz, which asks the person. A flag in the place
# of the folder is refused before any step.
out="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n -o /some/overlay core 2>&1)" && rc=0 || rc=$?
no_value="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n -o 2>&1)" && nv_rc=0 || nv_rc=$?
flag="$(HOME="$tmp/home" PATH="$base_path" /bin/bash "$ROOT/bootstrap/bootstrap.sh" -n -o --dev 2>&1)" && flag_rc=0 || flag_rc=$?
if [[ "$rc" -eq 0 && "$out" == *"[dry-run] rigz overlay add /some/overlay"*"[dry-run] rigz setup core"* && "$nv_rc" -eq 2 && "$flag_rc" -eq 2 \
    && "$no_value$flag" != *"==> [1/5]"* ]]; then
    ok "6. -o adds an overlay before rigz setup, and refuses a missing value or a flag in its place"
else
    bad "6. overlay" "rc=$rc $(grep 'rigz ' <<<"$out" || true) | nv=$nv_rc flag=$flag_rc"
fi

printf "bootstrap tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
