#!/usr/bin/env bash
# Unit tests for `rigz ai skill-eval` and `rigz ai skill-image` (SkillEvaluator Docker sandbox).
# A stub `docker` records its arguments, so no image is built or container started.
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"

passed=0
failed=0

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        (( ++passed )); printf "  ✔ %s\n" "$desc"
    else
        (( ++failed )); printf "  ✖ %s\n    missing: %s\n    in:      %s\n" "$desc" "$needle" "$haystack" >&2
    fi
}

assert_not_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        (( ++passed )); printf "  ✔ %s\n" "$desc"
    else
        (( ++failed )); printf "  ✖ %s\n    unexpected: %s\n    in:         %s\n" "$desc" "$needle" "$haystack" >&2
    fi
}

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        (( ++passed )); printf "  ✔ %s\n" "$desc"
    else
        (( ++failed )); printf "  ✖ %s\n    expected: %s\n    actual:   %s\n" "$desc" "$expected" "$actual" >&2
    fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
FAKE_BIN="$TMP_DIR/bin"
LOG="$TMP_DIR/docker.log"
mkdir -p "$FAKE_BIN" "$TMP_DIR/skill" "$TMP_DIR/empty"
printf -- '---\nname: demo\n---\n' > "$TMP_DIR/skill/SKILL.md"

cat > "$FAKE_BIN/docker" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    info) exit 0 ;;
    image) [[ "${2:-}" == "inspect" && -n "${STUB_NO_IMAGE:-}" ]] && exit 1; exit 0 ;;
    run)
        printf 'run %s\n' "$*" >> "$STUB_LOG"
        printf 'env provider=%s model=%s spector=%s/%s base=%s\n' "${SKILL_EVAL_LLM_PROVIDER:-}" "${SKILL_EVAL_LLM_MODEL:-}" \
            "${SKILLSPECTOR_PROVIDER:-}" "${SKILLSPECTOR_MODEL:-}" "${ANTHROPIC_BASE_URL:-${OPENAI_BASE_URL:-}}" >> "$STUB_LOG"
        if [[ -n "${STUB_REPORT_SRC:-}" ]]; then
            for a in "$@"; do
                [[ "$a" == *:/output ]] && cp "$STUB_REPORT_SRC" "${a%:/output}/skillevaluator-output-1.json"
            done
        fi
        exit "${STUB_RUN_RC:-0}" ;;
    build) printf 'build %s\n' "$*" >> "$STUB_LOG"; exit 0 ;;
esac
STUB
chmod +x "$FAKE_BIN/docker"

cat > "$TMP_DIR/report.json" <<'JSON'
{
  "overall_status": "failed", "publication_status": "fail",
  "skills": [{"name": "demo"}],
  "quality_summary": [{"overall_score": 81.5, "grade": "B",
    "dimensions": {"correctness": {"score": 90}, "efficiency": {"score": 70}}}],
  "harness_compatibility": {"/w/demo": [{"harness": "codex", "status": "loads"}]},
  "results": [
    {"validator": "Code Integrity", "passed": false, "status": "failed",
     "legacy": {"errors": ["Dead link in a.md: ../x.md"]}, "incomplete_scans": [],
     "findings": []},
    {"validator": "Security Scan", "passed": true, "incomplete_scans": [], "legacy": {"errors": []},
     "findings": [
       {"check_name": "Skill Enumeration (AS3)", "severity": "medium", "category": "SECURITY",
        "message": "Agent Snooping: example", "suggestion": "x", "occurrences": [{"file_path": "SKILL.md", "line_number": 7}]},
       {"check_name": "folder_hierarchy", "severity": "medium", "category": "SCHEMA",
        "message": "Not in skills/", "suggestion": "Move it", "occurrences": []},
       {"check_name": "quality_reliability", "severity": "low", "category": "QUALITY",
        "message": "No limitations documented", "suggestion": null, "occurrences": []}
     ]}
  ]
}
JSON

SUMMARY="$REPO_ROOT/modules/skill-eval/skill-eval-summary.sh"
cat > "$TMP_DIR/incomplete.json" <<'JSON'
{
  "overall_status": "incomplete", "publication_status": "incomplete",
  "skills": [{"name": "inc"}], "quality_summary": [], "harness_compatibility": {},
  "results": [
    {"validator": "Security Scan", "passed": false, "status": "incomplete",
     "incomplete_scans": ["skillspector"],
     "legacy": {"errors": ["skillspector JSON field 'analysis_completeness' reports incomplete analysis (status 'partial')"]},
     "findings": []}
  ]
}
JSON

export PATH="$FAKE_BIN:$PATH" STUB_LOG="$LOG" XDG_STATE_HOME="$TMP_DIR/state"
EVAL="$REPO_ROOT/modules/skill-eval/skill-eval.sh"
IMAGE_SH="$REPO_ROOT/modules/skill-eval/skill-image.sh"

printf "rigz ai skill-eval\n"

: > "$LOG"
(cd "$TMP_DIR" && bash "$EVAL" -o "$TMP_DIR/out" "$TMP_DIR/skill" >/dev/null 2>&1)
run="$(cat "$LOG")"
assert_contains "default run has no network" "--network none" "$run"
assert_contains "root filesystem is read-only" "--read-only" "$run"
assert_contains "all capabilities dropped" "--cap-drop ALL" "$run"
assert_contains "no-new-privileges set" "no-new-privileges" "$run"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"
if platform_is_linux; then
    assert_contains "container runs as the caller's uid and gid, so the report dir is writable on Linux" "--user $(id -u):$(id -g)" "$run"
    assert_contains "cache goes to the tmpfs for the non-image uid" "-e XDG_CACHE_HOME=/tmp" "$run"
else
    assert_not_contains "on macOS the image keeps its own uid" "--user " "$run"
fi
assert_not_contains "HOME is not moved, so the image's cached Gitleaks stays visible" "-e HOME=" "$run"
assert_contains "skill mounted read-only" "/workspace/skills/skill:ro" "$run"
assert_contains "default is Tier 1 without LLM" "--tiers 1 --no-llm" "$run"
assert_not_contains "docker socket never mounted" "docker.sock" "$run"

: > "$LOG"
SKILL_EVAL_LLM_API_KEY="s3cret-value" NVIDIA_API_KEY="nv-secret" \
    bash "$EVAL" -l -o "$TMP_DIR/out" "$TMP_DIR/skill" >/dev/null 2>&1
run="$(cat "$LOG")"
assert_not_contains "--llm drops --network none" "--network none" "$run"
assert_contains "--llm forwards a credential by name" "-e NVIDIA_API_KEY" "$run"
assert_not_contains "credential value never on the command line" "nv-secret" "$run"
assert_not_contains "second credential value never on the command line" "s3cret-value" "$run"
assert_contains "--llm runs the Tier 1 LLM analysis" "--tiers 1 --llm" "$run"

: > "$LOG"
bash "$EVAL" -o "$TMP_DIR/out" "$TMP_DIR/skill" -r sarif >/dev/null 2>&1
assert_contains "unknown flags are forwarded" "-r sarif" "$(cat "$LOG")"

assert_contains "summary mode asks the CLI for a JSON report" "-r json -r html" "$(cat "$LOG")"

: > "$LOG"
bash "$EVAL" -R -o "$TMP_DIR/out" "$TMP_DIR/skill" >/dev/null 2>&1
assert_not_contains "--raw keeps the CLI's own terminal view" "-r json" "$(cat "$LOG")"

rc=0; STUB_RUN_RC=1 bash "$EVAL" -o "$TMP_DIR/out" "$TMP_DIR/skill" >/dev/null 2>&1 || rc=$?
assert_eq "container exit code propagates" "1" "$rc"

rc=0; bash "$EVAL" "$TMP_DIR/empty" >/dev/null 2>&1 || rc=$?
assert_eq "directory without SKILL.md exits 2" "2" "$rc"

rc=0; (cd "$TMP_DIR/empty" && bash "$EVAL" >/dev/null 2>&1) || rc=$?
assert_eq "no argument scans the current directory and exits 2 when empty" "2" "$rc"

: > "$LOG"
STUB_NO_IMAGE=1 bash "$EVAL" -o "$TMP_DIR/out" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_contains "missing image triggers a build" "build " "$(cat "$LOG")"

printf "rigz ai skill-eval state dir and collections\n"

: > "$LOG"
bash "$EVAL" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_eq "a run without a report leaves no empty run folder" "0" "$(find "$TMP_DIR/state" -type d -name '[0-9]*Z' 2>/dev/null | wc -l | tr -d ' ')"
export STUB_REPORT_SRC="$TMP_DIR/report.json"
: > "$LOG"
bash "$EVAL" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_contains "default reports go to the state dir" "$TMP_DIR/state/rigz/modules/skill-eval/skill/" "$(cat "$LOG")"
assert_eq "default run links latest" "1" "$([[ -L "$TMP_DIR/state/rigz/modules/skill-eval/skill/latest" ]] && echo 1 || echo 0)"

for i in $(seq -w 1 12); do mkdir -p "$TMP_DIR/state/rigz/modules/skill-eval/skill/202601${i}T000000Z"; done
bash "$EVAL" "$TMP_DIR/skill" >/dev/null 2>&1 || true
# shellcheck disable=SC2012  # counts generated timestamp names
kept="$(ls -d "$TMP_DIR"/state/rigz/modules/skill-eval/skill/[0-9]*Z | wc -l | tr -d ' ')"
assert_eq "only the newest 10 runs are kept" "10" "$kept"

mkdir -p "$TMP_DIR/coll/a" "$TMP_DIR/coll/b" "$TMP_DIR/coll/.hidden" "$TMP_DIR/coll/nodoc"
printf -- '---\nname: a\n---\n' > "$TMP_DIR/coll/a/SKILL.md"
printf -- '---\nname: b\n---\n' > "$TMP_DIR/coll/b/SKILL.md"
table="$(bash "$EVAL" -o "$TMP_DIR/tout" "$TMP_DIR/coll" 2>/dev/null || true)"
assert_contains "folder table has a header" "SKILL" "$table"
assert_contains "folder table lists a skill and its grade" "a" "$table"
assert_contains "folder table counts failures" "0 passed, 2 need attention" "$table"

unset STUB_REPORT_SRC
: > "$LOG"
bash "$EVAL" -j -o "$TMP_DIR/cout" "$TMP_DIR/coll" >"$TMP_DIR/coll.json" 2>/dev/null || true
assert_eq "folder run starts one container per skill" "2" "$(grep -c '^run ' "$LOG")"
assert_contains "folder run mounts each skill" "/workspace/skills/b:ro" "$(cat "$LOG")"
assert_eq "folder JSON lists every skill" "2" "$(jq '.skills | length' "$TMP_DIR/coll.json")"
assert_eq "skills without a report are marked error" "error" "$(jq -r '.skills[0].gate' "$TMP_DIR/coll.json")"

printf "rigz ai skill-eval -l (LLM analysis)\n"

CLEAN=(env -u SKILL_EVAL_LLM_PROVIDER -u SKILL_EVAL_LLM_MODEL -u NVIDIA_API_KEY -u OPENAI_API_KEY -u ANTHROPIC_API_KEY -u SKILLSPECTOR_MODEL -u SKILLSPECTOR_PROVIDER -u ANTHROPIC_BASE_URL -u OPENAI_BASE_URL -u GEMINI_API_KEY -u GOOGLE_API_KEY)

: > "$LOG"
bash "$EVAL" -o "$TMP_DIR/lout" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_contains "without -l the container has no network" "--network none" "$(cat "$LOG")"

: > "$LOG"
"${CLEAN[@]}" SKILL_EVAL_LLM_PROVIDER=anthropic ANTHROPIC_API_KEY=tok-SECRET-VALUE bash "$EVAL" -l -o "$TMP_DIR/lout" "$TMP_DIR/skill" >/dev/null 2>"$TMP_DIR/llm.err" || true
llm="$(cat "$LOG")"
assert_contains "-l runs Tier 1 with the LLM stage" "--tiers 1 --llm" "$llm"
assert_not_contains "-l does not request Tier 2 (it needs embeddings)" "1,2" "$llm"
assert_not_contains "-l turns the network on" "--network none" "$llm"
assert_contains "the key is forwarded by name only" "-e ANTHROPIC_API_KEY" "$llm"
assert_not_contains "the key value never appears in the command" "tok-SECRET-VALUE" "$llm"
assert_contains "the user is told the skill text goes to a model" "sent to that model" "$(cat "$TMP_DIR/llm.err")"

: > "$LOG"
"${CLEAN[@]}" SKILL_EVAL_LLM_PROVIDER=openai OPENAI_API_KEY=k-own bash "$EVAL" -l -o "$TMP_DIR/lout" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_contains "explicit provider settings are forwarded by name" "-e OPENAI_API_KEY" "$(cat "$LOG")"
assert_not_contains "an explicit provider's key is not echoed" "k-own" "$(cat "$LOG")"

printf "rigz ai skill-eval -l (Gemini)\n"
: > "$LOG"
"${CLEAN[@]}" GEMINI_API_KEY="gem-SECRET" bash "$EVAL" -l -o "$TMP_DIR/lout" "$TMP_DIR/skill" >/dev/null 2>"$TMP_DIR/gem.err" || true
gem="$(cat "$LOG")"
assert_contains "GEMINI_API_KEY selects the openai adapter" "spector=openai/gemini-3.1-pro-preview" "$gem"
assert_contains "Gemini goes through Google's OpenAI-compatible endpoint" "base=https://generativelanguage.googleapis.com/v1beta/openai/" "$gem"
assert_contains "the key is forwarded by name as OPENAI_API_KEY" "-e OPENAI_API_KEY" "$gem"
assert_not_contains "the Gemini key value never appears in the command" "gem-SECRET" "$gem"
assert_not_contains "Gemini keeps the network on" "--network none" "$gem"
assert_contains "the user is told which provider gets the text" "Gemini API" "$(cat "$TMP_DIR/gem.err")"
: > "$LOG"
"${CLEAN[@]}" GOOGLE_API_KEY="goog-k" SKILL_EVAL_LLM_MODEL=gemini-custom bash "$EVAL" -l -o "$TMP_DIR/lout" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_contains "GOOGLE_API_KEY works and SKILL_EVAL_LLM_MODEL overrides the model" "spector=openai/gemini-custom" "$(cat "$LOG")"
: > "$LOG"
"${CLEAN[@]}" SKILL_EVAL_LLM_PROVIDER=anthropic ANTHROPIC_API_KEY=k GEMINI_API_KEY=g bash "$EVAL" -l -o "$TMP_DIR/lout" "$TMP_DIR/skill" >/dev/null 2>&1 || true
assert_contains "explicit provider settings win over a Gemini key" "provider=anthropic" "$(cat "$LOG")"

rc=0; "${CLEAN[@]}" GEMINI_API_KEY=g SKILL_EVAL_LLM_MODEL=claude-haiku-5-5 bash "$EVAL" -l "$TMP_DIR/skill" >/dev/null 2>&1 || rc=$?
assert_eq "a Haiku model is refused (override)" "2" "$rc"
rc=0; SKILL_EVAL_LLM_PROVIDER=anthropic ANTHROPIC_API_KEY=k SKILLSPECTOR_MODEL=Claude-HAIKU-x bash "$EVAL" -l "$TMP_DIR/skill" >/dev/null 2>&1 || rc=$?
assert_eq "a Haiku model is refused (SkillSpector model, any case)" "2" "$rc"

# -l only uses the environment: it never runs a token helper (ug), and without a provider it fails.
cat > "$FAKE_BIN/ug" <<'STUB'
#!/usr/bin/env bash
touch "$UG_MARK"
STUB
chmod +x "$FAKE_BIN/ug"
export UG_MARK="$TMP_DIR/ug-called"
rm -f "$UG_MARK"
rc=0; "${CLEAN[@]}" bash "$EVAL" -l "$TMP_DIR/skill" >/dev/null 2>"$TMP_DIR/none.err" || rc=$?
assert_eq "-l without any provider exits 2" "2" "$rc"
assert_eq "-l never runs a token helper" "0" "$([[ -e "$UG_MARK" ]] && echo 1 || echo 0)"
assert_contains "the error names GEMINI_API_KEY" "GEMINI_API_KEY" "$(cat "$TMP_DIR/none.err")"
rm -f "$FAKE_BIN/ug"

printf "rigz ai skill-eval repo discovery\n"

REPO="$TMP_DIR/repo"
mkdir -p "$REPO/.agents/skills/alpha" "$REPO/skills/beta" "$REPO/node_modules/pkg/skills/ghost" "$REPO/.git/x" "$REPO/docs"
for d in .agents/skills/alpha skills/beta node_modules/pkg/skills/ghost; do
    printf -- '---\nname: x\n---\n' > "$REPO/$d/SKILL.md"
done
ln -s "$REPO/.agents/skills/alpha" "$REPO/docs/alpha-link"
unset STUB_REPORT_SRC
: > "$LOG"
(cd "$REPO" && bash "$EVAL" -j -o "$TMP_DIR/rout" >"$TMP_DIR/repo.json" 2>/dev/null) || true
assert_eq "repo scan finds skills in hidden and nested folders" "2" "$(jq '.skills | length' "$TMP_DIR/repo.json")"
assert_eq "repo scan skips node_modules" "0" "$(jq '[.skills[] | select(.path | test("node_modules"))] | length' "$TMP_DIR/repo.json")"
assert_eq "symlinked copy is evaluated once" "1" "$(jq '[.skills[] | select(.skill | test("alpha"))] | length' "$TMP_DIR/repo.json")"
assert_contains "repo scan records each skill's path" ".agents/skills/alpha" "$(jq -r '.skills[].path' "$TMP_DIR/repo.json")"

mkdir -p "$TMP_DIR/one/deep/only"
printf -- '---\nname: only\n---\n' > "$TMP_DIR/one/deep/only/SKILL.md"
export STUB_REPORT_SRC="$TMP_DIR/report.json"
single="$(bash "$EVAL" -j -o "$TMP_DIR/oout" "$TMP_DIR/one" 2>/dev/null || true)"
assert_eq "a repo with one skill gives a single summary, not a table" "1" "$(jq -r '.schema' <<<"$single")"
assert_eq "single discovered skill is reported by name" "demo" "$(jq -r '.skill' <<<"$single")"
unset STUB_REPORT_SRC

rc=0; bash "$EVAL" -R "$TMP_DIR/coll" >/dev/null 2>&1 || rc=$?
assert_eq "--raw on a folder exits 2" "2" "$rc"

rc=0; bash "$EVAL" "$TMP_DIR/empty" >/dev/null 2>&1 || rc=$?
assert_eq "folder with no skills exits 2" "2" "$rc"

printf "rigz ai skill-eval -g (group of skills)\n"

PLUG="$TMP_DIR/plug"
mkdir -p "$PLUG/.claude-plugin" "$PLUG/skills/one" "$PLUG/skills/two"
printf -- '---\nname: one\n---\n' > "$PLUG/skills/one/SKILL.md"
printf -- '---\nname: two\n---\n' > "$PLUG/skills/two/SKILL.md"
printf '{"name": "my plug", "version": "1"}\n' > "$PLUG/.claude-plugin/plugin.json"
: > "$LOG"
bash "$EVAL" -g -o "$TMP_DIR/gout" "$PLUG" >/dev/null 2>&1 || true
grp="$(cat "$LOG")"
assert_contains "--group mounts the whole plugin folder once, named after the manifest" "$PLUG:/workspace/skills/my-plug:ro" "$grp"
assert_contains "--group validates it as a plugin" "--type plugin" "$grp"
assert_eq "--group runs one container, not one per skill" "1" "$(grep -c '^run ' "$LOG")"
assert_not_contains "--group does not mount a skill on its own" "$PLUG/skills/one:" "$grp"
assert_not_contains "without -g the type is left to auto-detection" "--type plugin" "$(: > "$LOG"; bash "$EVAL" -o "$TMP_DIR/gout2" "$PLUG/skills/one" >/dev/null 2>&1 || true; cat "$LOG")"

rc=0; bash "$EVAL" -g "$TMP_DIR/skill" >/dev/null 2>"$TMP_DIR/g.err" || rc=$?
assert_eq "--group on a folder without a plugin manifest exits 2" "2" "$rc"
assert_contains "--group names the manifest files it looks for" ".claude-plugin/plugin.json" "$(cat "$TMP_DIR/g.err")"

mkdir -p "$TMP_DIR/yplug"
printf 'name: yaml-plug\n' > "$TMP_DIR/yplug/agent_plugin.yaml"
: > "$LOG"; bash "$EVAL" -g -o "$TMP_DIR/gout3" "$TMP_DIR/yplug" >/dev/null 2>&1 || true
assert_contains "--group reads the name from agent_plugin.yaml" "/workspace/skills/yaml-plug:ro" "$(cat "$LOG")"

cat > "$TMP_DIR/plugin-report.json" <<'JSON'
{
  "overall_status": "failed", "publication_status": "incomplete",
  "target_path": "/workspace/skills/my-plug",
  "skills": [{"name": "[one] body_heading"}, {"name": "[one] line_count"}, {"name": "[two] body_heading"}],
  "results": [
    {"validator": "Plugin Schema & Bundle References", "passed": true, "incomplete_scans": [], "legacy": {"errors": []}, "findings": []},
    {"validator": "Security Scan", "passed": false, "status": "failed", "incomplete_scans": [],
     "legacy": {"errors": ["[two] [SECURITY-HIGH] something in SKILL.md:3"]}, "findings": []}
  ]
}
JSON
gsum="$(bash "$SUMMARY" "$TMP_DIR/plugin-report.json")"
assert_contains "a group summary names the group and its skills" "Skill group: my-plug  (2 skills: one, two)" "$gsum"
assert_contains "a group summary keeps the per-skill prefix on errors" "[two] [SECURITY-HIGH]" "$gsum"
assert_not_contains "a group summary hides an empty harness line" "Harness:" "$gsum"
gjson="$(bash "$SUMMARY" -j "$TMP_DIR/plugin-report.json")"
assert_eq "group JSON has kind group" "group" "$(jq -r '.kind' <<<"$gjson")"
assert_eq "group JSON lists the skills" "one,two" "$(jq -r '.skills | join(",")' <<<"$gjson")"

printf "rigz ai skill-eval summary\n"

out="$(bash "$SUMMARY" "$TMP_DIR/report.json")"
assert_contains "summary shows the gate" "Gate: failed" "$out"
assert_contains "summary shows quality" "Quality: 81.5 (B)" "$out"
assert_contains "summary lists blocking errors" "Dead link in a.md" "$out"
assert_contains "known pattern goes to review" "REVIEW (context decides) (1)" "$out"
assert_contains "review finding keeps its note" "Confirm the matches are example paths" "$out"
assert_contains "medium finding goes to fix" "FIX (1)" "$out"
assert_contains "reliability nudge goes to convention" "CONVENTION (optional) (1)" "$out"
assert_contains "summary states what was not proven" "Tier 3 (live agent lift) not run" "$out"
json="$(bash "$SUMMARY" -j "$TMP_DIR/report.json")"
assert_eq "JSON summary has one blocking validator" "1" "$(jq '.blocking | length' <<<"$json")"
assert_eq "JSON summary carries the report path" "$TMP_DIR/report.json" "$(jq -r '.report' <<<"$json")"
inc="$(bash "$SUMMARY" "$TMP_DIR/incomplete.json")"
assert_contains "a coverage gap is shown as INCOMPLETE, not BLOCKING" "INCOMPLETE (1)" "$inc"
assert_contains "no hard failure is reported" "Blocking: none" "$inc"
assert_contains "the summary explains a coverage gap is not a skill defect" "not a skill defect" "$inc"
assert_not_contains "no 'expected' note while a scanner gap exists" "expected: higher tiers" "$inc"
assert_not_contains "coverage gap is not listed under BLOCKING" "BLOCKING (" "$inc"


jq '.results[0].status = "failed" | .results[0].legacy.errors += ["[SECURITY-HIGH] x: y in SKILL.md:3"]' "$TMP_DIR/incomplete.json" > "$TMP_DIR/mixed.json"
mixed_out="$(bash "$SUMMARY" "$TMP_DIR/mixed.json")"
assert_contains "a failed scan keeps its real errors under BLOCKING" "[SECURITY-HIGH] x: y" "$mixed_out"
assert_contains "and its coverage gap under INCOMPLETE" "INCOMPLETE (1)" "$mixed_out"

rc=0; bash "$SUMMARY" "$TMP_DIR/nope.json" >/dev/null 2>&1 || rc=$?
assert_eq "missing report exits 1" "1" "$rc"

# -j must keep stdout pure JSON even when the first run builds the image.
out="$(STUB_NO_IMAGE=1 bash "$EVAL" -j -o "$TMP_DIR/out" "$TMP_DIR/skill" 2>/dev/null || true)"
assert_not_contains "image build output stays off stdout" "Building" "$out"
assert_eq "summary JSON declares a schema version" "1" "$(jq -r '.schema' <<<"$json")"

printf "rigz ai skill-image\n"

: > "$LOG"
STUB_NO_IMAGE=1 bash "$IMAGE_SH" >/dev/null 2>&1 || true
assert_contains "build uses the Dockerfile context" "modules/skill-eval/assets/skillevaluator" "$(cat "$LOG")"

: > "$LOG"
bash "$IMAGE_SH" -r >/dev/null 2>&1
assert_contains "--rebuild bypasses the cache" "--no-cache" "$(cat "$LOG")"

rc=0; bash "$IMAGE_SH" -S 2.13.4 >/dev/null 2>&1 || rc=$?
assert_eq "--spector without --lock exits 2" "2" "$rc"

rc=0; bash "$IMAGE_SH" -L latest >/dev/null 2>&1 || rc=$?
assert_eq "--lock needs a version number" "2" "$rc"

rc=0; bash "$IMAGE_SH" --bogus >/dev/null 2>&1 || rc=$?
assert_eq "unknown option exits 2" "2" "$rc"

printf "\n%d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
