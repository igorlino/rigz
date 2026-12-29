#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/skill-eval/skill-eval.sh
# Run SkillEvaluator against one skill, or every skill in a folder, inside a
# locked-down container. Default is Tier 1 static checks: no network, read-only
# root, read-only skill mount, all capabilities dropped. --llm re-enables the
# network and forwards provider credentials by name only (values never appear
# on a command line).

ROOT="$RIGZ_ROOT"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"
# shellcheck source=modules/skill-eval/lib/skill-sandbox.sh
source "$RIGZ_ROOT/modules/skill-eval/lib/skill-sandbox.sh"
KEEP_RUNS=10

# Variables forwarded into the container with --llm (by name: `-e NAME`).
LLM_ENV=(
    NVIDIA_API_KEY OPENAI_API_KEY OPENAI_BASE_URL ANTHROPIC_API_KEY ANTHROPIC_BASE_URL
    SKILL_EVAL_LLM_PROVIDER SKILL_EVAL_LLM_MODEL SKILL_EVAL_LLM_BASE_URL SKILL_EVAL_LLM_API_KEY
    SKILLSPECTOR_PROVIDER SKILLSPECTOR_MODEL
    AWS_REGION AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
)

GEMINI_BASE_URL="https://generativelanguage.googleapis.com/v1beta/openai/"
GEMINI_DEFAULT_MODEL="gemini-3.1-pro-preview"

show_usage() {
    cat <<'USAGE'
Usage: rigz ai skill-eval [OPTIONS] [skill-dir | folder | repo] [skillevaluator validate flags...]

Run SkillEvaluator in a Docker sandbox (Tier 1 static checks by default) and print
a triaged summary: gate, quality, blocking errors, then findings as
fix / review / convention / minor (rules: modules/skill-eval/data/skill-eval-triage.json).
With no path it scans the current directory. A folder or repo is searched for
SKILL.md files (6 levels deep; .git, node_modules and venvs skipped; symlinked
copies evaluated once) and summarized in one table. Each skill is mounted alone,
so links that leave a skill folder show up as dead links.
Unknown flags are forwarded to `skillevaluator validate`.

Options:
  -l, --llm            Add LLM security analysis (SkillSpector). Enables the network and
                       sends the skill text to a model. Provider, first match wins:
                       1. your provider variables (SKILL_EVAL_LLM_PROVIDER, *_API_KEY);
                       2. GEMINI_API_KEY (or GOOGLE_API_KEY): Gemini through Google's
                          OpenAI-compatible endpoint, model gemini-3.1-pro-preview.
                       Override the model with SKILL_EVAL_LLM_MODEL. Haiku models are refused: skill
                       evaluation needs Sonnet or higher. Tier 2 is not included: it needs
                       an embeddings provider.
  -g, --group          Evaluate the folder as one group of skills: a plugin with a
                       .claude-plugin/plugin.json (or agent_plugin.yaml). The whole folder is
                       mounted read-only and checked as a unit, with findings tagged by skill.
  -o, --output <dir>   Report directory (default: a new run folder under
                       ~/.local/state/rigz/modules/skill-eval/<skill>/, newest 10 kept, `latest` linked)
  -j, --json           Print the summary as JSON (for agents and scripts)
  -R, --raw            Print SkillEvaluator's own terminal report (single skill only)
  -h, --help           Show this help message

Tier 3 (live agent runs) is not supported: it needs a Docker socket.
Credentials never appear on a command line; they reach the container by variable name.
USAGE
}

use_llm=false
group=false
as_json=false
raw=false
output=""
target=""
extra=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -l|--llm) use_llm=true ;;
        -g|--group) group=true ;;
        -o|--output)
            [[ $# -ge 2 ]] || { echo "error: $1 needs a value" >&2; exit 2; }
            output="$2"; shift ;;
        -j|--json) as_json=true ;;
        -R|--raw) raw=true ;;
        -h|--help) show_usage; exit 0 ;;
        -*) extra+=("$1") ;;
        *)
            if [[ -z "$target" ]]; then target="$1"; else extra+=("$1"); fi ;;
    esac
    shift
done

[[ -n "$target" ]] || target="."
[[ -d "$target" ]] || { echo "error: not a directory: $target" >&2; exit 2; }
target="${target%/}"
[[ -n "$target" ]] || target="/"

# Find skills: the folder itself, or every SKILL.md below it. Parallel arrays
# (bash 3.2 has no associative arrays): real dir, unique name, display path.
skill_dirs=()
skill_names=()
skill_paths=()

add_skill() {
    local found_dir="$1" real name candidate n=1 i rel
    real="$(cd -- "$found_dir" && pwd -P)"
    for i in "${skill_dirs[@]+"${skill_dirs[@]}"}"; do
        [[ "$i" == "$real" ]] && return 0
    done
    name="$(basename -- "$real")"
    candidate="$name"
    while [[ " ${skill_names[*]+"${skill_names[*]}"} " == *" $candidate "* ]]; do
        n=$((n + 1)); candidate="$name-$n"
    done
    rel="${found_dir#"$target"}"; rel="${rel#/}"; [[ -n "$rel" ]] || rel="."
    skill_dirs+=("$real"); skill_names+=("$candidate"); skill_paths+=("$rel")
}

if [[ "$group" == true ]]; then
    # A group of skills that belong together is a plugin: SkillEvaluator checks the manifest and every
    # skill under it in one run, so a skill that points at a sibling or a shared file is judged with them.
    manifest=""
    for m in .claude-plugin/plugin.json agent_plugin.yaml agent_plugin.yml; do
        [[ -f "$target/$m" ]] && { manifest="$m"; break; }
    done
    [[ -n "$manifest" ]] || {
        echo "error: --group needs a plugin folder: no .claude-plugin/plugin.json, agent_plugin.yaml or agent_plugin.yml in $target" >&2
        exit 2
    }
    group_dir="$(cd -- "$target" && pwd -P)"
    if [[ "$manifest" == *.json ]]; then
        group_name="$(jq -r '.name // empty' "$target/$manifest" 2>/dev/null || true)"
    else
        group_name="$(sed -n 's/^name:[[:space:]]*//p' "$target/$manifest" | head -1 | tr -d "\"'")"
    fi
    [[ -n "$group_name" ]] || group_name="$(basename -- "$group_dir")"
    group_name="$(printf '%s' "$group_name" | tr -c 'A-Za-z0-9._-' '-')"
    skill_dirs=("$group_dir"); skill_names=("$group_name"); skill_paths=(".")
elif [[ -f "$target/SKILL.md" ]]; then
    add_skill "$target"
else
    while IFS= read -r f; do
        add_skill "$(dirname -- "$f")"
    done < <(find -L "$target" -maxdepth 6 \
        \( -name .git -o -name node_modules -o -name .venv -o -name venv -o -name __pycache__ \) -prune \
        -o -name SKILL.md -type f -print | sort)
fi
[[ ${#skill_dirs[@]} -gt 0 ]] || { echo "error: no SKILL.md in $target or below" >&2; exit 2; }
collection=false
[[ ${#skill_dirs[@]} -gt 1 ]] && collection=true
if [[ "$collection" == true && "$raw" == true ]]; then
    echo "error: --raw works on a single skill, not a folder" >&2
    exit 2
fi

# -l: pick the model provider. Explicit environment settings win, then a Gemini API key
# (GEMINI_API_KEY or GOOGLE_API_KEY).
LLM_SOURCE=""
refuse_small_model() {
    local m
    for m in "${SKILL_EVAL_LLM_MODEL:-}" "${SKILLSPECTOR_MODEL:-}"; do
        if [[ "$m" == *[Hh][Aa][Ii][Kk][Uu]* ]]; then
            echo "error: '$m' is a Haiku model; skill evaluation needs Sonnet or higher." >&2
            exit 2
        fi
    done
}

resolve_llm_provider() {
    refuse_small_model
    if [[ -n "${SKILL_EVAL_LLM_PROVIDER:-}" || -n "${NVIDIA_API_KEY:-}" \
        || -n "${OPENAI_API_KEY:-}" || -n "${ANTHROPIC_API_KEY:-}" ]]; then
        LLM_SOURCE="your environment"
        return 0
    fi
    # SkillSpector has no Gemini adapter, but Google serves an OpenAI-compatible endpoint, so the
    # `openai` adapter talks to Gemini. The key is re-exported under the name that adapter reads.
    local gemini_key="${GEMINI_API_KEY:-${GOOGLE_API_KEY:-}}"
    if [[ -n "$gemini_key" ]]; then
        local gmodel="${SKILL_EVAL_LLM_MODEL:-$GEMINI_DEFAULT_MODEL}"
        export OPENAI_API_KEY="$gemini_key" OPENAI_BASE_URL="$GEMINI_BASE_URL"
        export SKILL_EVAL_LLM_PROVIDER=openai SKILL_EVAL_LLM_MODEL="$gmodel"
        export SKILLSPECTOR_PROVIDER=openai SKILLSPECTOR_MODEL="$gmodel"
        LLM_SOURCE="the Gemini API ($gmodel)"
        return 0
    fi
    echo "error: -l needs a model provider. Set GEMINI_API_KEY (or GOOGLE_API_KEY)," >&2
    echo "       or SKILL_EVAL_LLM_PROVIDER and its API key." >&2
    exit 2
}

if [[ "$use_llm" == true ]]; then
    command -v jq >/dev/null 2>&1 || { echo "error: jq not found" >&2; exit 1; }
    resolve_llm_provider
    echo "LLM analysis via $LLM_SOURCE. The skill text is sent to that model." >&2
fi

sandbox_require_docker
sandbox_require_image "$ROOT"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
stamp="$(date -u +%Y%m%dT%H%M%SZ)"

# Where reports for skill $1 go; sets OUT_DIR. Default is a fresh state-dir run
# folder; an explicit -o is used as given (per-skill subfolder for a folder run).
choose_outdir() {
    local name="$1"
    if [[ -n "$output" ]]; then
        OUT_DIR="$output"
        [[ "$collection" == true ]] && OUT_DIR="$output/$name"
    else
        OUT_DIR="$STATE_ROOT/$name/$stamp"
    fi
    mkdir -p "$OUT_DIR"
    OUT_DIR="$(cd -- "$OUT_DIR" && pwd -P)"
}

# Point `latest` at this run and drop old runs. Only touches the state dir.
rotate_runs() {
    local name="$1" i
    local runs=()
    [[ -z "$output" ]] || return 0
    ln -sfn "$OUT_DIR" "$STATE_ROOT/$name/latest"
    # Run folders are UTC stamps, so the glob sorts oldest first.
    for i in "$STATE_ROOT/$name"/[0-9]*Z; do
        [[ -d "$i" ]] && runs+=("$i")
    done
    for ((i = 0; i < ${#runs[@]} - KEEP_RUNS; i++)); do
        rm -rf -- "${runs[i]}"
    done
    return 0
}

# A failed run (no report) must not leave an empty run folder in the state dir.
drop_empty_outdir() {
    [[ -z "$output" ]] && rmdir "$OUT_DIR" 2>/dev/null
    return 0
}

# Run the container for one skill. Sets EV_RC and EV_REPORT (empty if none written).
evaluate() {
    local name="$1" skill_abs="$2"
    # Run as the caller's uid on Linux and WSL2: the bind-mounted report dir is owned by the host user, and
    # the image's own uid (10001) cannot write to it ("Unsafe report output path"). Keep the image HOME: the
    # pinned Gitleaks is cached there, and moving HOME makes the secrets check silently "not run".
    # Docker Desktop on macOS maps the owner of a bind mount itself, so the image keeps its own uid there.
    local user_args=()
    platform_is_linux && user_args=(--user "$(id -u):$(id -g)" -e XDG_CACHE_HOME=/tmp)
    local cmd=(docker run "${SANDBOX_FLAGS[@]}"
        "${user_args[@]}"
        -v "$skill_abs:/workspace/skills/$name:ro"
        -v "$OUT_DIR:/output")
    local validate var

    if [[ "$use_llm" == true ]]; then
        for var in "${LLM_ENV[@]}"; do
            [[ -n "${!var:-}" ]] && cmd+=(-e "$var")
        done
        validate=(validate "/workspace/skills/$name" --tiers 1 --llm)
    else
        cmd+=(--network none)
        validate=(validate "/workspace/skills/$name" --tiers 1 --no-llm)
    fi

    cmd+=("$IMAGE" "${validate[@]}" -o /output)
    # The summary reads the JSON report; the CLI's own terminal view is for --raw.
    [[ "$raw" == false ]] && cmd+=(-r json -r html)
    [[ "$group" == true ]] && cmd+=(--type plugin)
    [[ ${#extra[@]} -gt 0 ]] && cmd+=("${extra[@]}")

    EV_RC=0
    EV_REPORT=""
    EV_LOG="$TMP_DIR/$name.log"
    # A report is this run's when it is newer than the marker or did not exist before the run.
    # Both checks: `-nt` has whole-second resolution on bash 3.2 (a report written in the same
    # second is missed), and a name can repeat when two runs in one second share OUT_DIR.
    local marker="$TMP_DIR/$name.marker" before f
    before="$(ls -1 "$OUT_DIR" 2>/dev/null || true)"
    : > "$marker"

    if [[ "$raw" == true ]]; then
        "${cmd[@]}" || EV_RC=$?
        return 0
    fi

    "${cmd[@]}" >"$EV_LOG" 2>&1 || EV_RC=$?
    for f in "$OUT_DIR"/skillevaluator-output-*.json; do
        [[ -e "$f" ]] || continue
        if [[ "$f" -nt "$marker" ]] || ! grep -qxF -- "${f##*/}" <<<"$before"; then EV_REPORT="$f"; fi
    done
    return 0
}

for name in "${skill_names[@]}"; do
    case "$name" in
        *[:,]*) echo "error: skill folder name must not contain ':' or ',': $name" >&2; exit 2 ;;
    esac
done

if [[ "$collection" == false ]]; then
    name="${skill_names[0]}"
    choose_outdir "$name"
    evaluate "$name" "${skill_dirs[0]}"

    if [[ "$raw" == true ]]; then
        rotate_runs "$name"
        echo "reports: $OUT_DIR" >&2
        exit "$EV_RC"
    fi
    if [[ -z "$EV_REPORT" ]]; then
        # No report: usage error, missing provider, or crash. Show what the CLI said.
        cat "$EV_LOG" >&2
        drop_empty_outdir
        exit "${EV_RC:-1}"
    fi
    rotate_runs "$name"
    summary_args=("$EV_REPORT")
    [[ "$as_json" == true ]] && summary_args=(-j "$EV_REPORT")
    bash "$ROOT/modules/skill-eval/skill-eval-summary.sh" "${summary_args[@]}"
    echo "html:   ${EV_REPORT%.json}.html" >&2
    exit "$EV_RC"
fi

# Folder of skills: evaluate each, then one table.
worst=0
n=0
for idx in "${!skill_dirs[@]}"; do
    n=$((n + 1))
    name="${skill_names[idx]}"
    echo "[$n/${#skill_dirs[@]}] ${skill_paths[idx]}" >&2
    choose_outdir "$name"
    evaluate "$name" "${skill_dirs[idx]}"
    if [[ -n "$EV_REPORT" ]]; then
        rotate_runs "$name"
        bash "$ROOT/modules/skill-eval/skill-eval-summary.sh" -j "$EV_REPORT" \
            | jq --arg path "${skill_paths[idx]}" --arg name "$name" '. + {path: $path, skill: $name}' > "$TMP_DIR/$name.json"
    else
        drop_empty_outdir
        jq -n --arg skill "$name" --arg path "${skill_paths[idx]}" --arg log "$(tail -3 "$EV_LOG" | tr '\n' ' ')" \
            '{schema: 1, skill: $skill, path: $path, gate: "error", publication: null, quality: null, blocking: [], buckets: {}, error: $log}' \
            > "$TMP_DIR/$name.json"
        [[ $EV_RC -eq 0 ]] && EV_RC=1
    fi
    [[ $EV_RC -gt $worst ]] && worst=$EV_RC
done

all="$(jq -s --arg folder "$target" '{schema: 1, folder: $folder, skills: .}' "$TMP_DIR"/*.json)"

if [[ "$as_json" == true ]]; then
    echo "$all"
else
    jq -r '
        def cnt($b): (.buckets[$b] // []) | map(.count) | add // 0;
        (["SKILL","GATE","GRADE","SCORE","BLOCKING","FIX","REVIEW","PATH"] | @tsv),
        (.skills | sort_by([ (if .gate == "passed" then 1 else 0 end), .skill ])[]
         | [ .skill, .gate, (.quality.grade // "-"), (.quality.score // "-"),
             (.blocking | length), cnt("fix"), cnt("review"), .path ] | @tsv)
    ' <<<"$all" | column -t -s "$(printf '\t')"
    jq -r '
        (.skills | length) as $n
        | ([.skills[] | select(.gate == "passed")] | length) as $ok
        | "", "\($n) skills: \($ok) passed, \($n - $ok) need attention",
        ([.skills[] | select(.gate == "error")] | if length > 0 then "Could not evaluate: " + (map(.skill) | join(", ")) else empty end)
    ' <<<"$all"
    if [[ -n "$output" ]]; then echo "reports: $output/<skill>/" >&2; else echo "reports: $STATE_ROOT/<skill>/latest" >&2; fi
    echo "detail:  rigz ai skill-eval <path>" >&2
fi
exit "$worst"
