#!/usr/bin/env bash
# Tests for lib/platform.sh: the words for a system, and the seams that set them.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

# Each case runs in a new shell with a clean set of the variables that the library reads.
run() {
    env -u RIGZ_PLATFORM_OS -u RIGZ_PLATFORM_ARCH -u RIGZ_PLATFORM_WSL -u WSL_DISTRO_NAME -u WSL_INTEROP -u XDG_CACHE_HOME -u XDG_CONFIG_HOME \
        HOME=/home/u "$@" bash -c 'source "$0/lib/platform.sh"; eval "$1"' "$ROOT" "$CODE" 2>&1
}

echo "platform.sh"
CODE='platform_os; platform_arch'
out="$(run env)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" =~ ^(macos|linux)$'\n'(amd64|arm64)$ ]]; then ok "1. this machine has a known system and architecture"; else bad "1. real probes" "rc=$rc $out"; fi

CODE='platform_os; platform_is_linux && echo linux-yes; platform_is_macos || echo macos-no'
out="$(run env RIGZ_PLATFORM_OS=linux)"
if [[ "$out" == $'linux\nlinux-yes\nmacos-no' ]]; then ok "2. RIGZ_PLATFORM_OS sets the system"; else bad "2. system seam" "$out"; fi

CODE='platform_is_wsl && echo wsl || echo plain'
out="$(run env RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=1)"
if [[ "$out" == wsl ]]; then ok "3. RIGZ_PLATFORM_WSL=1 is WSL"; else bad "3. WSL seam on" "$out"; fi
out="$(run env RIGZ_PLATFORM_OS=linux RIGZ_PLATFORM_WSL=0 WSL_DISTRO_NAME=Ubuntu)"
if [[ "$out" == plain ]]; then ok "4. RIGZ_PLATFORM_WSL=0 wins over the WSL variables"; else bad "4. WSL seam off" "$out"; fi
out="$(run env RIGZ_PLATFORM_OS=macos WSL_DISTRO_NAME=Ubuntu)"
if [[ "$out" == plain ]]; then ok "5. macOS is never WSL"; else bad "5. macOS and WSL" "$out"; fi

CODE='platform_cache_home; platform_config_home'
out="$(run env RIGZ_PLATFORM_OS=macos)"
if [[ "$out" == $'/home/u/Library/Caches\n/home/u/Library/Application Support' ]]; then ok "6. macOS folders"; else bad "6. macOS folders" "$out"; fi
out="$(run env RIGZ_PLATFORM_OS=linux)"
if [[ "$out" == $'/home/u/.cache\n/home/u/.config' ]]; then ok "7. Linux folders"; else bad "7. Linux folders" "$out"; fi
out="$(run env RIGZ_PLATFORM_OS=macos XDG_CONFIG_HOME=/x/config XDG_CACHE_HOME=/x/cache)"
if [[ "$out" == $'/home/u/Library/Caches\n/x/config' ]]; then ok "8. XDG_CONFIG_HOME wins on macOS; the cache folder stays the one of macOS"; else bad "8. XDG on macOS" "$out"; fi

CODE='platform_arch'
out="$(run env RIGZ_PLATFORM_ARCH=amd64)"
if [[ "$out" == amd64 ]]; then ok "9. RIGZ_PLATFORM_ARCH sets the architecture"; else bad "9. architecture seam" "$out"; fi

# 10. No script outside the library asks uname: the words for a system have one source.
listed="$(cd "$ROOT" && git ls-files -co --exclude-standard 'scripts/*.sh' 'tests/*.sh')"
hits=""
while IFS= read -r f; do
    # bootstrap.sh runs on a new machine before anything else is there, so it asks by itself.
    case "$f" in lib/platform.sh | tests/shell/test-platform.sh | bootstrap/bootstrap.sh) continue ;; esac
    [[ -f "$ROOT/$f" ]] || continue
    found="$(grep -nE '(^|[^#]*[^[:alnum:]_#])uname([[:space:]]|\)|$)' "$ROOT/$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
    [[ -n "$found" ]] && hits+="$f: $found"$'\n'
done <<<"$listed"
if [[ -z "$hits" ]]; then ok "10. no script calls uname itself"; else bad "10. uname outside platform.sh" "$hits"; fi

printf "platform tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
