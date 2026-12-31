#!/usr/bin/env bash
# scripts/module-pins.py raise: the version, the address, the sha256 and the size of a pin change
# together, in the file of the pin and in a file that repeats it, and a failed download writes
# nothing; stale and the checks before a raise, with a gh of this test; and the issue of the
# nightly run. The files come from a folder of this test: no network, and no gh of the machine.
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

if ! command -v python3 > /dev/null || ! command -v git > /dev/null; then
    echo "  ⏭ skipped, needs python3 and git"
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sum() { python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

# A source with two versions of two files, and a checkout with two pins and a copy of one.
src="$tmp/src"
mkdir -p "$src/v1.0.0" "$src/v1.1.0" "$tmp/co/modules/demo/data" "$tmp/co/bootstrap"
printf 'old a\n' > "$src/v1.0.0/tool-a.bin"
printf 'old b\n' > "$src/v1.0.0/tool-b.bin"
printf 'the new a\n' > "$src/v1.1.0/tool-a.bin"
printf 'the new b, longer\n' > "$src/v1.1.0/tool-b.bin"
old_a="$(sum "$src/v1.0.0/tool-a.bin")"
old_b="$(sum "$src/v1.0.0/tool-b.bin")"
cd "$tmp/co"
git init -q .
cat > modules/demo/data/downloads.json <<JSON
{
  "downloads": {
    "other": {
      "version": "v1.0.0",
      "files": {
        "any": {"url": "file://$src/v1.0.0/tool-b.bin", "sha256": "$old_b", "size": 6}
      }
    },
    "tool": {
      "version": "1.0.0",
      "files": {
        "linux/amd64": {
          "url": "file://$src/v1.0.0/tool-a.bin",
          "sha256": "$old_a",
          "size": 6
        },
        "linux/arm64": {
          "url": "file://$src/v1.0.0/tool-b.bin",
          "sha256": "$old_b",
          "size": 6
        }
      }
    }
  }
}
JSON
printf 'TOOL_SHA256="%s"\n' "$old_a" > bootstrap/copy.sh
cp modules/demo/data/downloads.json "$tmp/before.json"

# 1. A version that has no file: an error, and nothing is written.
out="$(python3 "$ROOT/scripts/module-pins.py" raise tool v9.9.9 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 1 && "$out" == *"nothing was written"* ]] && cmp -s modules/demo/data/downloads.json "$tmp/before.json"; then
    ok "1. a download that fails writes nothing"
else
    bad "1. failed download" "rc=$rc $out"
fi

# 2. A name that is no pin, and no name at all.
python3 "$ROOT/scripts/module-pins.py" raise nothing v1.1.0 > /dev/null 2>&1 && rc=0 || rc=$?
python3 "$ROOT/scripts/module-pins.py" raise > /dev/null 2>&1 && rc2=0 || rc2=$?
if [[ "$rc" -eq 2 && "$rc2" -eq 2 ]]; then
    ok "2. an unknown name and a missing name are wrong arguments"
else
    bad "2. arguments" "rc=$rc rc2=$rc2"
fi

# 3. The raise: both files of the pin, its version in the form it had, the copy; the other pin stays.
out="$(python3 "$ROOT/scripts/module-pins.py" raise tool v1.1.0 2>&1)" && rc=0 || rc=$?
new_a="$(sum "$src/v1.1.0/tool-a.bin")"
new_b="$(sum "$src/v1.1.0/tool-b.bin")"
tool="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["downloads"]; t=d["tool"]; a=t["files"]["linux/amd64"]; b=t["files"]["linux/arm64"]; o=d["other"]; print(t["version"], a["sha256"], a["size"], a["url"].split("/")[-2], b["sha256"], b["size"], o["version"], o["files"]["any"]["url"].split("/")[-2], o["files"]["any"]["size"])' modules/demo/data/downloads.json)"
copy="$(cat bootstrap/copy.sh)"
if [[ "$rc" -eq 0 && "$tool" == "1.1.0 $new_a 10 v1.1.0 $new_b 18 v1.0.0 v1.0.0 6" && "$copy" == "TOOL_SHA256=\"$new_a\"" ]]; then
    ok "3. raise changes the version, the addresses, the hashes and the sizes of one pin, and the copy of its hash"
else
    bad "3. raise" "rc=$rc tool=$tool copy=$copy out=$out"
fi

# 4. A second raise to the same version changes nothing.
cp modules/demo/data/downloads.json "$tmp/after.json"
out="$(python3 "$ROOT/scripts/module-pins.py" raise tool v1.1.0 2>&1)" && rc=0 || rc=$?
if [[ "$rc" -eq 0 && "$out" == *"already"* ]] && cmp -s modules/demo/data/downloads.json "$tmp/after.json"; then
    ok "4. a pin that is at the version already stays as it is"
else
    bad "4. same version" "rc=$rc $out"
fi

# 5. stale, for a pin that names a commit: the newest commit that changed the file can be an
#    older one than the pinned, and the pin is then not behind. A gh of this test answers.
mkdir -p "$tmp/st/modules/demo/data" "$tmp/bin"
cd "$tmp/st"
git init -q .
pinned="1111111111111111111111111111111111111111"
last="2222222222222222222222222222222222222222"
cat > modules/demo/data/downloads.json <<JSON
{"downloads": {"script": {"version": "$pinned", "files": {"any":
  {"url": "https://raw.githubusercontent.com/example/tool/$pinned/install.sh", "sha256": "$old_a", "size": 6}}}}}
JSON
cat > "$tmp/bin/gh" <<GH
#!/usr/bin/env bash
case "\$*" in
    --version) echo "gh stub" ;;
    *"commits?path=install.sh"*) echo '{"ref": "$last", "date": "2026-01-01T00:00:00Z", "by": "someone"}' ;;
    *"compare/$last...$pinned"*) echo "{\"status\": \"\${STUB_STATUS:-ahead}\"}" ;;
    *) exit 1 ;;
esac
GH
chmod +x "$tmp/bin/gh"
ahead="$(PATH="$tmp/bin:$PATH" python3 "$ROOT/scripts/module-pins.py" stale 2>&1)" && arc=0 || arc=$?
behind="$(PATH="$tmp/bin:$PATH" STUB_STATUS=behind python3 "$ROOT/scripts/module-pins.py" stale 2>&1)" && brc=0 || brc=$?
if [[ "$arc" -eq 0 && "$ahead" == "newest "*"script"* && "$brc" -eq 1 && "$behind" == "behind "*"111111111111 -> 222222222222"* ]]; then
    ok "5. a pin at a commit that has the newest change of its file is not behind, and one without it is"
else
    bad "5. stale of a commit" "arc=$arc $ahead | brc=$brc $behind"
fi

# 6. stale, for a pin of a release: behind; held when its hold names the newest version, and
#    behind again when the hold names an older one; a repository that moved is named.
mkdir -p "$tmp/rel/modules/demo/data" "$tmp/rel/scripts" "$tmp/relbin"
cd "$tmp/rel"
git init -q .
write_pin() { # $1: the hold member with its comma, or nothing
    cat > modules/demo/data/downloads.json <<JSON
{"downloads": {"app": {"version": "1.0.0", $1"files": {"any":
  {"url": "https://github.com/example/app/releases/download/v1.0.0/app.deb", "sha256": "$old_a", "size": 6}}}}}
JSON
}
cat > "$tmp/relbin/gh" <<'GH'
#!/usr/bin/env bash
# STUB_NOW: the name of the repository now. STUB_BY: the publisher of v2.0.0. STUB_DATE: its date.
# STUB_ISSUE: the number of the open issue. Calls on issues are written to $STUB_LOG.
case "$*" in
    --version) echo "gh stub" ;;
    *"releases/latest"*) echo "{\"ref\": \"v2.0.0\", \"date\": \"${STUB_DATE:-2026-02-01T00:00:00Z}\", \"by\": \"${STUB_BY:-maker}\"}" ;;
    *"releases/tags/v1.0.0"*) echo '{"date": "2026-01-01T00:00:00Z", "by": "maker", "assets": []}' ;;
    *"releases/tags/v2.0.0"*) echo "{\"date\": \"${STUB_DATE:-2026-02-01T00:00:00Z}\", \"by\": \"${STUB_BY:-maker}\", \"assets\": []}" ;;
    "api repos/example/app --jq"*) echo "{\"name\": \"${STUB_NOW:-example/app}\"}" ;;
    "issue list"*) echo "${STUB_ISSUE:-}" ;;
    issue*) echo "$*" >> "$STUB_LOG" ;;
    *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
GH
chmod +x "$tmp/relbin/gh"
pins() { PATH="$tmp/relbin:$PATH" python3 "$ROOT/scripts/module-pins.py" "$@" 2>&1; }
write_pin ''
behind="$(STUB_NOW=other/app pins stale)" && brc=0 || brc=$?
write_pin '"hold": {"version": "v2.0.0", "reason": "not now"}, '
held="$(pins stale)" && hrc=0 || hrc=$?
write_pin '"hold": {"version": "v1.5.0", "reason": "not now"}, '
ended="$(pins stale)" && erc=0 || erc=$?
if [[ "$brc" -eq 1 && "$behind" == "behind "*"v1.0.0 -> v2.0.0"*"the repository is now other/app"* \
    && "$hrc" -eq 0 && "$held" == "held "*"hold: not now"*"0 behind, 1 held"* \
    && "$erc" -eq 1 && "$ended" == "behind "*"the hold is for v1.5.0"* ]]; then
    ok "6. a pin with a hold for the newest version is held and not behind; a hold for an older one ends; a moved repository is named"
else
    bad "6. stale of a release" "brc=$brc $behind | hrc=$hrc $held | erc=$erc $ended"
fi

# 7. raise, for a pin of a release: a named version that is young, another publisher, a moved
#    repository, a hold and a fact that cannot be read are each refused before a file is read.
write_pin ''
cp modules/demo/data/downloads.json "$tmp/rel-before.json"
young="$(STUB_DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)" pins raise app v2.0.0)" && yrc=0 || yrc=$?
other="$(STUB_BY=someone-else pins raise app 2.0.0)" && orc=0 || orc=$?
moved="$(STUB_NOW=other/app pins raise app)" && mrc=0 || mrc=$?
unread="$(pins raise app v3.0.0)" && urc=0 || urc=$?
same=0; cmp -s modules/demo/data/downloads.json "$tmp/rel-before.json" && same=1
write_pin '"hold": {"version": "v2.0.0", "reason": "not now"}, '
holds="$(pins raise app)" && orc2=0 || orc2=$?
if [[ "$yrc" -eq 1 && "$young" == *"younger than 3 days"* && "$orc" -eq 1 && "$other" == *"CHANGED: v1.0.0 was published by maker, v2.0.0 by someone-else"* \
    && "$mrc" -eq 1 && "$moved" == *"MOVED: example/app is now other/app"* && "$urc" -eq 1 && "$unread" == *"could not be read (gh: Not Found (HTTP 404))"* \
    && "$orc2" -eq 1 && "$holds" == *"the pin has a hold"* && "$same" -eq 1 ]]; then
    ok "7. raise refuses a young named version, another publisher, a moved repository, an unread fact and a hold, and writes nothing"
else
    bad "7. raise of a release" "yrc=$yrc $young | orc=$orc $other | mrc=$mrc $moved | urc=$urc $unread | orc2=$orc2 $holds | same=$same"
fi

# 8. pins-issue.sh: a pin behind opens the issue, or replaces the text of the open one; no pin
#    behind closes it; and a pin behind is never a failure.
mkdir -p scripts && cp "$ROOT/scripts/module-pins.py" scripts/
export STUB_LOG="$tmp/issue.log"
issue() { PATH="$tmp/relbin:$PATH" bash "$ROOT/scripts/pins-issue.sh" 2>&1; }
write_pin ''
: > "$STUB_LOG"; issue > /dev/null && c1=0 || c1=$?; opened="$(cat "$STUB_LOG")"
: > "$STUB_LOG"; STUB_ISSUE=7 issue > /dev/null && c2=0 || c2=$?; edited="$(cat "$STUB_LOG")"
write_pin '"hold": {"version": "v2.0.0", "reason": "not now"}, '
: > "$STUB_LOG"; STUB_ISSUE=7 issue > /dev/null && c3=0 || c3=$?; closed="$(cat "$STUB_LOG")"
: > "$STUB_LOG"; issue > /dev/null && c4=0 || c4=$?; nothing="$(cat "$STUB_LOG")"
if [[ "$c1$c2$c3$c4" == 0000 && "$opened" == "issue create --title Pinned downloads"* && "$edited" == "issue edit 7 --body-file"* \
    && "$closed" == "issue close 7 --comment"* && -z "$nothing" ]]; then
    ok "8. pins-issue.sh opens, replaces and closes one issue, and does not fail for a pin that is behind"
else
    bad "8. pins-issue.sh" "$c1$c2$c3$c4 | $opened | $edited | $closed | $nothing"
fi

printf "module-pins tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
