#!/usr/bin/env bash
# Tests lib/shell-setup.sh: the block of rigz in ~/.zshrc and the shims in ~/.local/bin.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
unset RIGZ_SHIM_DIR RIGZ_ZSHRC

# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"
bin="$HOME/.local/bin"
zshrc="$HOME/.zshrc"

echo "shims"
# 1. Fifteen shims, each one runs rigz and holds no path.
shell_shims_install
count="$(find "$bin" -type f -perm -u+x | wc -l | tr -d ' ')"
paths="$(grep -l '/' "$bin"/s-* "$bin"/sbx-* | xargs grep -L '^#!/usr/bin/env bash$' || true)"
body="$(sed -n 3p "$bin/sbx-antigravity") | $(sed -n 3p "$bin/s-claude")"
slashes="$(tail -n +2 "$bin"/s-codex | grep -c '/' || true)"
if [[ "$count" == 15 && -z "$paths" && "$slashes" == 0 && "$body" == 'exec rigz ai agy -r -s sbx "$@" | exec rigz ai claude -r -s seatbelt "$@"' ]]; then
    ok "1. setup writes fifteen shims; each runs rigz ai <agent> with its tier and holds no path"
else
    bad "1. shims" "count=$count body=$body slashes=$slashes"
fi

# 2. Every shim is ok, and a second install changes nothing.
before="$(cat "$bin"/*)"
shell_shims_install
states="$(while IFS= read -r n; do shell_shim_state "$n"; done < <(shell_shim_names) | sort -u)"
if [[ "$states" == ok && "$(cat "$bin"/*)" == "$before" ]]; then ok "2. every shim is ok, and a second install changes nothing"; else bad "2. states" "$states"; fi

# 3. A shim with old content of rigz is stale, and the install repairs it.
printf '#!/usr/bin/env bash\n# managed by rigz\nexec rigz ai claude "$@"\n' > "$bin/s-claude"
stale="$(shell_shim_state s-claude)"
shell_shims_install
if [[ "$stale" == stale && "$(shell_shim_state s-claude)" == ok ]]; then ok "3. a stale shim of rigz is repaired"; else bad "3. stale" "$stale"; fi

# 4. A file of the user and a link are foreign: both are kept, named, and the install fails.
printf '#!/bin/sh\necho mine\n' > "$bin/s-codex"
rm -f "$bin/sbx-agy"; ln -s "$bin/s-codex" "$bin/sbx-agy"
rc=0; out="$(shell_shims_install 2>&1)" || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"$bin/s-codex was not written by rigz"* && "$out" == *"$bin/sbx-agy was not written by rigz"* ]] \
    && [[ "$(cat "$bin/s-codex")" == $'#!/bin/sh\necho mine' && -L "$bin/sbx-agy" && "$(shell_shim_state s-copilot)" == ok ]]; then
    ok "4. a file of the user and a link are kept and named, the install fails, the other shims are written"
else
    bad "4. foreign" "rc=$rc $out"
fi

# 5. The removal takes the shims of rigz and leaves the two foreign ones.
shell_shims_remove
left="$(find "$bin" -mindepth 1 | sed "s#$bin/##" | sort | tr '\n' ' ')"
if [[ "$left" == "s-codex sbx-agy " ]]; then ok "5. the removal leaves only the files that rigz did not write"; else bad "5. remove" "$left"; fi

echo "startup block"
# 6. The block goes to the end of the file, and the lines of the user stay.
printf 'export EDITOR=vim\nalias ll="ls -l"\n' > "$zshrc"
missing="$(shell_block_state)"
shell_block_install
if [[ "$missing" == missing && "$(shell_block_state)" == ok && "$(head -n 2 "$zshrc")" == $'export EDITOR=vim\nalias ll="ls -l"' ]] \
    && [[ "$(tail -n 3 "$zshrc")" == "$(shell_block_text)" ]]; then
    ok "6. the block goes to the end, and the lines of the user stay"
else
    bad "6. install" "$(cat "$zshrc")"
fi

# 7. The block holds one line of code, and no path.
code="$(shell_block_text | grep -v '^#')"
if [[ "$code" == 'command -v rigz >/dev/null 2>&1 && eval "$(rigz shell init zsh)"' ]]; then ok "7. the block is one line that evaluates rigz shell init, with no path"; else bad "7. block" "$code"; fi

# 8. A second install changes nothing: one block.
before="$(cat "$zshrc")"
shell_block_install; shell_block_install
if [[ "$(cat "$zshrc")" == "$before" && "$(grep -c 'rigz shell init' "$zshrc")" == 1 ]]; then ok "8. a second install keeps one block"; else bad "8. twice" "$(cat "$zshrc")"; fi

# 9. A changed block is stale; the install puts it right and keeps what the user added after it.
{ shell_block_strip "$zshrc"; printf '%s\neval "$(old thing)"\n%s\nexport AFTER=1\n' "$RIGZ_BLOCK_START" "$RIGZ_BLOCK_END"; } > "$zshrc.t"
mv "$zshrc.t" "$zshrc"
stale="$(shell_block_state)"
shell_block_install
if [[ "$stale" == stale && "$(shell_block_state)" == ok ]] && grep -qx 'export AFTER=1' "$zshrc" && ! grep -q 'old thing' "$zshrc"; then
    ok "9. a stale block is replaced, and a line after it stays"
else
    bad "9. stale" "$stale $(cat "$zshrc")"
fi

# 10. The startup file of a dotfile manager is a link: the link stays, its target gets the block.
mkdir -p "$tmp/dotfiles"
mv "$zshrc" "$tmp/dotfiles/zshrc"; ln -s "$tmp/dotfiles/zshrc" "$zshrc"
shell_block_remove; shell_block_install
if [[ -L "$zshrc" && "$(grep -c 'rigz shell init' "$tmp/dotfiles/zshrc")" == 1 ]]; then ok "10. a startup file that is a link stays a link"; else bad "10. link" "$(ls -l "$zshrc")"; fi

# 11. The removal takes the block and nothing else.
shell_block_remove
if [[ "$(shell_block_state)" == missing ]] && grep -qx 'export EDITOR=vim' "$zshrc" && grep -qx 'export AFTER=1' "$zshrc" && ! grep -q 'rigz' "$zshrc"; then
    ok "11. the removal takes the block and nothing else"
else
    bad "11. remove" "$(cat "$zshrc")"
fi

# 12. No startup file yet: the install makes one with the block.
rm -f "$zshrc"
shell_block_install
if [[ "$(cat "$zshrc")" == "$(shell_block_text)" ]]; then ok "12. without a startup file the install makes one"; else bad "12. new file" "$(cat "$zshrc")"; fi

echo "the shell itself"
# 13. zsh evaluates the block with the real binary, and a shim then runs a command through rigz.
rigz="$ROOT/rigz"
if [[ ! -x "$rigz" ]] && command -v go >/dev/null 2>&1; then
    rigz="$tmp/rigz"; (cd "$ROOT" && go build -o "$rigz" ./cmd/rigz)
fi
if [[ -x "$rigz" ]] && command -v zsh >/dev/null 2>&1; then
    mkdir -p "$tmp/rbin"; ln -sf "$rigz" "$tmp/rbin/rigz"
    rm -f "${bin:?}"/*; shell_shims_install
    base_path="$(dirname "$(command -v bash)"):/usr/bin:/bin"
    out="$(PATH="$tmp/rbin:$base_path" ZDOTDIR="$HOME" zsh -i -c 'print -r -- "op=$OP_BIOMETRIC_UNLOCK_ENABLED"; print -r -- "path=$PATH"; s-claude -h | head -n 3' 2>&1)" && rc=0 || rc=$?
    if [[ "$out" == *"op=true"* && "$out" == *"path=$bin:"* && "$out" == *[Uu]sage* ]]; then
        ok "13. zsh evaluates the block, gets the shim folder on PATH, and a shim runs its command through rigz"
    else
        bad "13. zsh" "rc=$rc $out"
    fi
else
    printf "  ⏭ 13. zsh evaluates the block and a shim runs through rigz (skipped, needs zsh and the rigz binary or Go)\n"
fi

printf "shell setup tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
