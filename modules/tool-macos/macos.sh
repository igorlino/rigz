#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

# modules/tool-macos/macos.sh
# Checks or applies sensible macOS developer defaults (Finder, Keyboard repeat, .DS_Store).

show_usage() {
    cat <<'EOF'
Usage: rigz tool macos [OPTIONS]

Options:
  -c, --check   Show current macOS developer preferences (Finder, Keyboard, .DS_Store) (default)
  -a, --apply   Apply recommended macOS developer defaults and restart Finder
  -h, --help    Show this help message

Without options, runs --check.
EOF
}

read_default() {
    local domain="$1" key="$2" fallback="${3:-unset}"
    defaults read "$domain" "$key" 2>/dev/null || echo "$fallback"
}

check_macos_defaults() {
    echo "==> Checking macOS developer defaults..."
    if ! platform_is_macos; then
        echo "  ℹ️   Not running on macOS; skipping."
        return 0
    fi

    printf "  • Finder show hidden files (AppleShowAllFiles):          %s\n" "$(read_default com.apple.finder AppleShowAllFiles false)"
    printf "  • Finder show all extensions (AppleShowAllExtensions):   %s\n" "$(read_default NSGlobalDomain AppleShowAllExtensions 0)"
    printf "  • Finder show path bar (ShowPathbar):                    %s\n" "$(read_default com.apple.finder ShowPathbar 0)"
    printf "  • Finder show status bar (ShowStatusBar):                %s\n" "$(read_default com.apple.finder ShowStatusBar 0)"
    printf "  • Avoid .DS_Store on network (DSDontWriteNetworkStores): %s\n" "$(read_default com.apple.desktopservices DSDontWriteNetworkStores false)"
    printf "  • Avoid .DS_Store on USB (DSDontWriteUSBStores):         %s\n" "$(read_default com.apple.desktopservices DSDontWriteUSBStores false)"
    printf "  • Keyboard KeyRepeat rate (lower=faster, recommended 2): %s\n" "$(read_default NSGlobalDomain KeyRepeat default)"
    printf "  • Keyboard InitialKeyRepeat (recommended 15):            %s\n" "$(read_default NSGlobalDomain InitialKeyRepeat default)"
}

apply_macos_defaults() {
    echo "==> Applying macOS developer defaults..."
    if ! platform_is_macos; then
        echo "  ❌  Not running on macOS." >&2
        return 1
    fi

    # Finder preferences
    defaults write com.apple.finder AppleShowAllFiles -bool true
    defaults write NSGlobalDomain AppleShowAllExtensions -bool true
    defaults write com.apple.finder ShowPathbar -bool true
    defaults write com.apple.finder ShowStatusBar -bool true
    defaults write com.apple.finder FXDefaultSearchScope -string "SCcf"
    defaults write com.apple.finder FXEnableExtensionChangeWarning -bool false

    # Prevent .DS_Store creation on network and USB volumes
    defaults write com.apple.desktopservices DSDontWriteNetworkStores -bool true
    defaults write com.apple.desktopservices DSDontWriteUSBStores -bool true

    # Fast keyboard repeat rate for coding
    defaults write NSGlobalDomain KeyRepeat -int 2
    defaults write NSGlobalDomain InitialKeyRepeat -int 15

    killall Finder 2>/dev/null || true
    echo "  ✅  Applied Finder, Keyboard, and .DS_Store developer defaults."
}

mode="check"
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--check)
            mode="check"
            shift
            ;;
        -a|--apply)
            mode="apply"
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

case "$mode" in
    check)
        check_macos_defaults
        ;;
    apply)
        apply_macos_defaults
        ;;
esac
