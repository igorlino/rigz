#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-omz/omz.sh
# Manages Oh My Zsh (~/.oh-my-zsh), Powerlevel10k theme, custom zsh plugins, and ~/.zshrc integration.

ROOT="$RIGZ_ROOT"
cd "$ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

OMZ_DIR="${ZSH:-$HOME/.oh-my-zsh}"
OMZ_CUSTOM="${ZSH_CUSTOM:-$OMZ_DIR/custom}"
ZSHRC="$HOME/.zshrc"

OMZ_REPO_URL="${OMZ_REPO_URL:-https://github.com/ohmyzsh/ohmyzsh.git}"
P10K_REPO_URL="${P10K_REPO_URL:-https://github.com/romkatv/powerlevel10k.git}"
AUTOSUGGESTIONS_REPO_URL="${AUTOSUGGESTIONS_REPO_URL:-https://github.com/zsh-users/zsh-autosuggestions.git}"
SYNTAX_HIGHLIGHTING_REPO_URL="${SYNTAX_HIGHLIGHTING_REPO_URL:-https://github.com/zsh-users/zsh-syntax-highlighting.git}"
AUTOCOMPLETE_REPO_URL="${AUTOCOMPLETE_REPO_URL:-https://github.com/marlonrichert/zsh-autocomplete.git}"

show_usage() {
    cat <<'EOF'
Usage: rigz tool omz [OPTIONS]

Install, verify, or update Oh My Zsh, Powerlevel10k theme, and custom zsh plugins.

Options:
  -c, --check     Verify Oh My Zsh, Powerlevel10k, custom plugins, and ~/.zshrc setup (default)
  -i, --install   Install Oh My Zsh, Powerlevel10k, custom plugins, and configure ~/.zshrc
  -p, --plugins   Install/update custom plugins (zsh-autosuggestions, zsh-syntax-highlighting, zsh-autocomplete)
  -t, --theme     Install/update Powerlevel10k theme and configure ZSH_THEME in ~/.zshrc
  -f, --font      Install MesloLGS NF into the Windows host (WSL2) or ~/.local/share/fonts (Linux)
  -u, --update    Update Oh My Zsh, Powerlevel10k, and all custom plugins via git pull
  -h, --help      Show this help message

Without options, runs --check.
EOF
}

clone_or_update_repo() {
    local name="$1"
    local repo_url="$2"
    local target_dir="$3"
    local mode="${4:-install}"

    if [[ -d "$target_dir/.git" || -d "$target_dir" ]]; then
        if [[ "$mode" == "update" && -d "$target_dir/.git" ]]; then
            echo "  → Updating $name..."
            git -C "$target_dir" pull --ff-only --quiet || true
            echo "  ✅  Updated $name ($target_dir)"
        else
            echo "  ✅  $name already installed ($target_dir)"
        fi
        return 0
    fi

    mkdir -p "$(dirname "$target_dir")"
    echo "  → Cloning $name into $target_dir..."
    git clone --depth=1 "$repo_url" "$target_dir"
    echo "  ✅  Installed $name ($target_dir)"
}

install_omz_core() {
    echo "==> Ensuring Oh My Zsh is installed..."
    clone_or_update_repo "Oh My Zsh" "$OMZ_REPO_URL" "$OMZ_DIR" "install"
    mkdir -p "$OMZ_CUSTOM/themes" "$OMZ_CUSTOM/plugins"
}

install_p10k_theme() {
    local mode="${1:-install}"
    echo "==> Ensuring Powerlevel10k theme & MesloLGS Nerd Font..."
    clone_or_update_repo "powerlevel10k" "$P10K_REPO_URL" "$OMZ_CUSTOM/themes/powerlevel10k" "$mode"
    install_meslo_font
}

# The four faces, pinned in data/downloads.json: "<download id>:<file name>".
MESLO_FONTS=(
    "meslo-regular:MesloLGS NF Regular.ttf"
    "meslo-bold:MesloLGS NF Bold.ttf"
    "meslo-italic:MesloLGS NF Italic.ttf"
    "meslo-bold-italic:MesloLGS NF Bold Italic.ttf"
)

# download_meslo_fonts <folder> <where>: copy the four pinned faces into the folder.
download_meslo_fonts() {
    local font_dir="$1" where="$2" entry file
    for entry in "${MESLO_FONTS[@]}"; do
        echo "  → Downloading ${entry#*:} to $where..."
        if file="$(fetch_pinned "${entry%%:*}")"; then
            cp "$file" "$font_dir/${entry#*:}"
        else
            echo "  ⚠️   ${entry#*:} was not downloaded"
        fi
    done
}

# Windows Terminal renders the prompt, so under WSL2 the font must live on the Windows host.
install_meslo_font() {
    [[ "${OMZ_SKIP_FONT:-0}" != "1" ]] || return 0
    local win_home="" font_dir
    if is_wsl && win_home="$(resolve_win_home 2>/dev/null)"; then
        font_dir="$win_home/AppData/Local/Microsoft/Windows/Fonts"
        if [[ -f "/mnt/c/Windows/Fonts/MesloLGS NF Regular.ttf" || -f "$font_dir/MesloLGS NF Regular.ttf" ]]; then
            echo "  ✅  MesloLGS NF font present on the Windows host"
            set_windows_terminal_font
            return 0
        fi
        mkdir -p "$font_dir"
        download_meslo_fonts "$font_dir" "the Windows user font folder"
        # Per-user fonts need a registry entry to show up in Windows Terminal.
        run_pwsh '
$dir = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
$key = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts"
foreach ($n in @("Regular","Bold","Italic","Bold Italic")) {
  $file = Join-Path $dir "MesloLGS NF $n.ttf"
  if (Test-Path $file) { New-ItemProperty -Path $key -Name "MesloLGS NF $n (TrueType)" -Value $file -PropertyType String -Force | Out-Null }
}
' >/dev/null || true
        echo "  ✅  Installed MesloLGS NF for Windows"
        set_windows_terminal_font
        return 0
    fi
    if platform_is_macos && command -v brew &>/dev/null; then
        [[ -f "$HOME/Library/Fonts/MesloLGS NF Regular.ttf" || -f "/Library/Fonts/MesloLGS NF Regular.ttf" ]] \
            || brew install --cask font-meslo-lg-nerd-font || true
        return 0
    fi
    font_dir="$HOME/.local/share/fonts"
    if [[ -f "$font_dir/MesloLGS NF Regular.ttf" ]]; then
        echo "  ✅  MesloLGS NF font present"
        return 0
    fi
    mkdir -p "$font_dir"
    download_meslo_fonts "$font_dir" "$font_dir"
}

# Point Windows Terminal's default profile at MesloLGS NF (WSL2 only). An existing different face is kept
# unless OMZ_FORCE_TERMINAL_FONT=1; the original settings.json is saved once as settings.json.wtoolz-bak.
set_windows_terminal_font() {
    is_wsl || return 0
    command -v python3 &>/dev/null || { echo "  ⚠️   python3 missing; set the Windows Terminal font to 'MesloLGS NF' by hand"; return 0; }
    local settings result force=()
    if ! settings="$(find_windows_terminal_settings)"; then
        echo "  ℹ️   Windows Terminal settings.json not found; set the font face to 'MesloLGS NF' by hand"
        return 0
    fi
    [[ "${OMZ_FORCE_TERMINAL_FONT:-0}" == "1" ]] && force=(--force)
    if ! result="$(python3 -I "$RIGZ_LIB/settings_json.py" terminal-font "$settings" "MesloLGS NF" "${force[@]}" 2>&1)"; then
        echo "  ⚠️   Could not edit $settings: $result"
        return 0
    fi
    case "$result" in
        changed)   echo "  ✅  Windows Terminal default font set to MesloLGS NF (backup: settings.json.wtoolz-bak)" ;;
        unchanged) echo "  ✅  Windows Terminal default font is already MesloLGS NF" ;;
        kept:*)    echo "  ⚠️   Windows Terminal default font is '${result#kept:}'; rerun with OMZ_FORCE_TERMINAL_FONT=1 to switch to MesloLGS NF" ;;
    esac
}

install_custom_plugins() {
    local mode="${1:-install}"
    echo "==> Ensuring Oh My Zsh custom plugins..."
    clone_or_update_repo "zsh-autosuggestions" "$AUTOSUGGESTIONS_REPO_URL" "$OMZ_CUSTOM/plugins/zsh-autosuggestions" "$mode"
    clone_or_update_repo "zsh-syntax-highlighting" "$SYNTAX_HIGHLIGHTING_REPO_URL" "$OMZ_CUSTOM/plugins/zsh-syntax-highlighting" "$mode"
    clone_or_update_repo "zsh-autocomplete" "$AUTOCOMPLETE_REPO_URL" "$OMZ_CUSTOM/plugins/zsh-autocomplete" "$mode"
}

configure_zshrc() {
    echo "==> Configuring Oh My Zsh & Powerlevel10k in ~/.zshrc..."
    touch "$ZSHRC"

    # 1. Prepend Powerlevel10k instant prompt + Oh My Zsh bootstrap at the top of ~/.zshrc if ZSH is not configured
    if ! grep -q 'oh-my-zsh\.sh' "$ZSHRC" 2>/dev/null; then
        local tmp_zshrc="${ZSHRC}.tmp.$$"
        cat > "$tmp_zshrc" <<'EOF'
# Enable Powerlevel10k instant prompt. Should stay close to the top of ~/.zshrc.
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# Path to your Oh My Zsh installation.
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="powerlevel10k/powerlevel10k"

plugins=(git zsh-autosuggestions zsh-syntax-highlighting)

[[ -s "$ZSH/oh-my-zsh.sh" ]] && source "$ZSH/oh-my-zsh.sh"

# To customize prompt, run `p10k configure` or edit ~/.p10k.zsh.
[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh

EOF
        cat "$ZSHRC" >> "$tmp_zshrc"
        mv "$tmp_zshrc" "$ZSHRC"
        echo "  ✅  Added Oh My Zsh, Powerlevel10k, and plugins bootstrap to ~/.zshrc"
    else
        if grep -q '^ZSH_THEME=' "$ZSHRC" 2>/dev/null; then
            sed -i.bak 's|^ZSH_THEME=.*|ZSH_THEME="powerlevel10k/powerlevel10k"|' "$ZSHRC" && rm -f "${ZSHRC}.bak"
        fi
        if ! grep -q 'p10k\.zsh' "$ZSHRC" 2>/dev/null; then
            printf '\n# To customize prompt, run `p10k configure` or edit ~/.p10k.zsh.\n[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh\n' >> "$ZSHRC"
        fi
        echo "  ✅  Verified Oh My Zsh & Powerlevel10k configuration in ~/.zshrc"
    fi
}

check_omz() {
    local ok=1
    echo "==> Checking Oh My Zsh & Zsh environment..."

    if [[ -f "$OMZ_DIR/oh-my-zsh.sh" ]]; then
        printf "  ✅  Oh My Zsh installed (%s)\n" "$OMZ_DIR"
    else
        printf "  ❌  Oh My Zsh not installed at %s — run: rigz tool omz -i\n" "$OMZ_DIR"
        ok=0
    fi

    if [[ -d "$OMZ_CUSTOM/themes/powerlevel10k" ]]; then
        printf "  ✅  Powerlevel10k theme installed\n"
    else
        printf "  ⚠️   Powerlevel10k theme not installed — run: rigz tool omz -t\n"
        ok=0
    fi

    for plugin in zsh-autosuggestions zsh-syntax-highlighting zsh-autocomplete; do
        if [[ -d "$OMZ_CUSTOM/plugins/$plugin" ]]; then
            printf "  ✅  Plugin installed: %s\n" "$plugin"
        else
            printf "  ⚠️   Plugin missing: %s — run: rigz tool omz -p\n" "$plugin"
        fi
    done

    if [[ -f "$ZSHRC" ]] && grep -q 'oh-my-zsh\.sh' "$ZSHRC" 2>/dev/null; then
        printf "  ✅  ~/.zshrc sources oh-my-zsh.sh\n"
    else
        printf "  ❌  ~/.zshrc does not source oh-my-zsh.sh — run: rigz tool omz -i\n"
        ok=0
    fi

    [[ "$ok" -eq 1 ]]
}

do_check=0
do_install=0
do_plugins=0
do_theme=0
do_update=0
do_font=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            do_check=1
            shift
            ;;
        -i|--install)
            do_install=1
            shift
            ;;
        -p|--plugins)
            do_plugins=1
            shift
            ;;
        -t|--theme)
            do_theme=1
            shift
            ;;
        -u|--update)
            do_update=1
            shift
            ;;
        -f|--font)
            do_font=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

if [[ "$do_check" -eq 0 && "$do_install" -eq 0 && "$do_plugins" -eq 0 && "$do_theme" -eq 0 && "$do_update" -eq 0 && "$do_font" -eq 0 ]]; then
    do_check=1
fi

rc=0
ran_step=0

if [[ "$do_install" -eq 1 ]]; then
    install_omz_core || rc=1
    echo
    install_p10k_theme "install" || rc=1
    echo
    install_custom_plugins "install" || rc=1
    echo
    configure_zshrc || rc=1
    ran_step=1
fi

if [[ "$do_theme" -eq 1 && "$do_install" -eq 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    install_omz_core || rc=1
    install_p10k_theme "install" || rc=1
    configure_zshrc || rc=1
    ran_step=1
fi

if [[ "$do_plugins" -eq 1 && "$do_install" -eq 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    install_omz_core || rc=1
    install_custom_plugins "install" || rc=1
    ran_step=1
fi

if [[ "$do_font" -eq 1 && "$do_install" -eq 0 && "$do_theme" -eq 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    install_meslo_font || rc=1
    ran_step=1
fi

if [[ "$do_update" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    clone_or_update_repo "Oh My Zsh" "$OMZ_REPO_URL" "$OMZ_DIR" "update" || rc=1
    install_p10k_theme "update" || rc=1
    install_custom_plugins "update" || rc=1
    ran_step=1
fi

if [[ "$do_check" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    check_omz || rc=1
fi

exit "$rc"
