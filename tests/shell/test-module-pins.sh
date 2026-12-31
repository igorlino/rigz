#!/usr/bin/env bash
# scripts/module-pins.py raise: the version, the address, the sha256 and the size of a pin change
# together, in the file of the pin and in a file that repeats it, and a failed download writes
# nothing. The files come from a folder of this test: no network, and no gh.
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

printf "module-pins tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
