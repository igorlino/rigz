#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/shell-setup.sh
source "$RIGZ_LIB/shell-setup.sh"

# The check of the core: the tools that every script needs, rigz on PATH, the one block in
# ~/.zshrc, the shell files of the modules, and gik. Each module checks its own tools.
platform_is_linux && ensure_brew_in_path

faults=0
fault() { faults=$((faults + 1)); }

echo "==> Checking core CLI tools..."
if platform_is_macos; then
    # Stock macOS has bash 3.2. rigz finds a bash 5 for the scripts; just and a script that
    # somebody starts by hand take the bash that is first on PATH.
    path_bash="$(command -v bash || true)"
    path_bash_major="$("${path_bash:-false}" -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null || echo 0)"
    if [[ "$path_bash_major" -ge 5 ]]; then
        printf "  ✅  %-12s (%s, %s)\n" "bash" "$path_bash" "$("$path_bash" -c 'echo "$BASH_VERSION"')"
    elif [[ -x /opt/homebrew/bin/bash || -x /usr/local/bin/bash ]]; then
        printf "  ❌  %-12s %s on PATH is bash %s; Homebrew bash is installed but later on PATH — add to ~/.zprofile: eval \"\$(%s shellenv)\"\n" \
            "bash" "$path_bash" "$path_bash_major" "$(command -v brew || echo /opt/homebrew/bin/brew)"
        fault
    else
        printf "  ❌  %-12s %s is bash %s; rigz needs 5+ — run: brew install bash\n" "bash" "$path_bash" "$path_bash_major"
        fault
    fi
fi
# What rigz itself needs. The install hook of this module brings them, so a machine after
# rigz setup core has them all. Go is the business of tool-go.
for cmd in just jq rumdl shellcheck git; do
    if command -v "$cmd" &>/dev/null; then
        extra_info=""
        printf "  ✅  %-12s (%s)%s\n" "$cmd" "$(command -v "$cmd")" "$extra_info"
    else
        printf "  ❌  %-12s MISSING\n" "$cmd"
        fault
    fi
done

if command -v brew &>/dev/null; then
    analytics_state="$(brew analytics state 2>/dev/null || true)"
    if grep -q "analytics are disabled" <<<"$analytics_state"; then
        printf "  ✅  %-12s analytics disabled\n" "brew"
    else
        printf "  ❌  %-12s analytics enabled (run: rigz setup core)\n" "brew"
        fault
    fi
fi

echo
echo "==> Checking developer CLI utilities (Brewfile)..."
# Tools of a person: a missing one is a note. A module that needs one checks it itself (tool-op,
# sbx, tool-eza).
utils=(op docker gh go eza direnv rg fd bat fzf delta lazygit zoxide tldr 7zz shfmt rclone)
platform_is_macos && utils=(mas "${utils[@]}")
missing_utils=0
for util in "${utils[@]}"; do
    if command -v "$util" &>/dev/null; then
        printf "  ✅  %-12s (%s)\n" "$util" "$(command -v "$util")"
    else
        printf "  ⚠️  %-12s not installed (run: rigz apps bundle -i)\n" "$util"
        missing_utils=$((missing_utils + 1))
    fi
done

echo
echo "==> Checking rigz & ~/.zshrc integration..."
# The block in ~/.zshrc and every shim run rigz by name, so rigz must be on PATH.
if command -v rigz &>/dev/null; then
    printf "  ✅  %-24s (%s)\n" "rigz" "$(command -v rigz)"
else
    printf "  ❌  %-24s not on PATH: the startup block and the shims do nothing without it\n" "rigz"
    fault
fi

# gik opens a repo in a git client; gik -C -j reports its clients and helper tools.
if command -v gik &>/dev/null; then
    gik_report="$(gik -C -j 2>/dev/null || true)"
    if jq -e '(.clients | any(.installed)) and (.tools | all(.installed))' >/dev/null 2>&1 <<<"$gik_report"; then
        printf "  ✅  %-24s (%s, client: %s)\n" "gik" "$(command -v gik)" \
            "$(jq -r '[.clients[] | select(.default) | .name][0] // "?"' <<<"$gik_report")"
    else
        gik_missing="$(jq -r '[(if (.clients | any(.installed)) then empty else "a git client" end), (.tools[] | select(.installed | not) | .name)] | join(", ")' <<<"$gik_report" 2>/dev/null || true)"
        # A note: a git client is a tool of a person, and rigz setup core does not install one.
        printf "  ⚠️  %-24s missing: %s (run: gik -C)\n" "gik" "${gik_missing:-unknown}"
    fi
else
    printf "  ❌  %-24s MISSING (run: brew trust --formula igorlino/tap/gik && brew install igorlino/tap/gik, or rigz setup core)\n" "gik"
    fault
fi

if [[ ":$PATH:" == *":$HOME/.local/bin:"* ]]; then
    # shellcheck disable=SC2088
    printf "  ✅  %-24s in PATH\n" "~/.local/bin"
else
    # shellcheck disable=SC2088
    printf "  ⚠️  %-24s not in current PATH (reload shell or run: rigz setup core)\n" "~/.local/bin"
fi

if [[ -f "$(shell_zshrc)" ]]; then
    case "$(shell_block_state)" in
        ok)
            printf "  ✅  %-24s one managed block in ~/.zshrc\n" "rigz shell init"
            ;;
        stale)
            printf "  ❌  %-24s the managed block in ~/.zshrc was changed (run: rigz setup core)\n" "rigz shell init"
            fault
            ;;
        *)
            printf "  ❌  %-24s missing from ~/.zshrc (run: rigz setup core)\n" "rigz shell init"
            fault
            ;;
    esac
    # rigz leaves a shell file out when it does not parse, so that the shell still starts.
    # The shell then lacks what the file adds, and only this check says so.
    if command -v rigz &>/dev/null; then
        init_out="$(rigz shell init zsh 2>&1 || true)"
        left_out="$(grep 'left out' <<<"$init_out" || true)"
        if [[ -z "$left_out" && "$init_out" == *"source "* ]]; then
            printf "  ✅  %-24s every shell file loads\n" "rigz shell files"
        else
            printf "  ❌  %-24s %s\n" "rigz shell files" "${left_out:-$init_out}"
            fault
        fi
    fi
else
    # shellcheck disable=SC2088
    printf "  ❌  %-24s MISSING (run: rigz setup core)\n" "~/.zshrc"
    fault
fi

# The command names of the overlays. One that is not in place is a fault that the configure hook
# repairs; one that another program has is for a person, and is a note here.
if [[ -n "${RIGZ_BIN:-}" ]]; then
    names_rc=0
    names_out="$("$RIGZ_BIN" overlay names -c 2>&1)" || names_rc=$?
    [[ -z "$names_out" ]] || printf '%s\n' "$names_out"
    [[ "$names_rc" -ne 1 ]] || fault
fi

if [[ "$faults" -gt 0 ]]; then
    hook_exit failed "$faults of the core checks failed" "rigz doctor --fix core"
fi
if [[ "$missing_utils" -gt 0 ]]; then
    hook_exit ok "the core tools, rigz and its startup block are in place; $missing_utils optional tools are missing ({{run: rigz doctor -v core}})"
fi
hook_exit ok "the core tools, rigz and its startup block are in place"
