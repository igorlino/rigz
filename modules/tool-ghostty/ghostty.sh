#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/tool-ghostty/ghostty.sh
# Installs Ghostty and configures recommended terminal settings (font-size = 28,
# window-padding-balance = true, window-save-state = always, mouse-hide-while-typing = true),
# preserving existing configuration and comments when a config file is already in place.

ROOT="$RIGZ_ROOT"
cd "$ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
ensure_brew_in_path

DEFAULT_FONT_SIZE="28"
MACOS_CONFIG_PATH="$HOME/Library/Application Support/com.mitchellh.ghostty/config"
XDG_CONFIG_PATH="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config"

show_usage() {
    cat <<EOF
Usage: rigz tool ghostty [OPTIONS] [<size>]

Options:
  -f, --font-size <size>   Set font-size in Ghostty config (default: ${DEFAULT_FONT_SIZE})
  -s, --size <size>        Alias for --font-size
  -c, --check              Verify Ghostty installation and configured settings
  -i, --install            Install Ghostty via Homebrew Cask if missing
  -h, --help               Show this help message

Without options, configures Ghostty settings (font-size = ${DEFAULT_FONT_SIZE},
window-padding-balance = true, window-save-state = always, mouse-hide-while-typing = true),
preserving any existing Ghostty configuration file in place.
EOF
}

resolve_ghostty_config() {
    if [[ -n "${GHOSTTY_CONFIG_PATH:-}" ]]; then
        printf '%s\n' "$GHOSTTY_CONFIG_PATH"
        return 0
    fi
    local candidate
    for candidate in \
        "$HOME/Library/Application Support/com.mitchellh.ghostty/config" \
        "$HOME/Library/Application Support/com.mitchellh.ghostty/config.ghostty" \
        "${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config" \
        "${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config.ghostty"; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    if platform_is_macos; then
        printf '%s\n' "$MACOS_CONFIG_PATH"
    else
        printf '%s\n' "$XDG_CONFIG_PATH"
    fi
}

find_ghostty_bin() {
    if command -v ghostty &>/dev/null; then
        command -v ghostty
        return 0
    fi
    if [[ -x "/Applications/Ghostty.app/Contents/MacOS/ghostty" ]]; then
        printf '%s\n' "/Applications/Ghostty.app/Contents/MacOS/ghostty"
        return 0
    fi
    return 1
}

validate_font_size() {
    local size="$1"
    if [[ ! "$size" =~ ^[0-9]+(\.[0-9]+)?$ ]] || ! awk -v s="$size" 'BEGIN { exit !(s > 0) }'; then
        echo "❌ Error: Invalid font-size '$size' (expected a positive number, e.g. ${DEFAULT_FONT_SIZE})" >&2
        return 1
    fi
}

read_config_key() {
    local config_file="$1"
    local key="$2"
    [[ -f "$config_file" ]] || return 1
    awk -v k="$key" '
        /^[[:space:]]*#/ { next }
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            eq = index(line, "=")
            if (eq > 0) {
                lhs = substr(line, 1, eq - 1)
                sub(/[[:space:]]+$/, "", lhs)
                if (lhs == k) {
                    rhs = substr(line, eq + 1)
                    sub(/^[[:space:]]+/, "", rhs)
                    sub(/[[:space:]]+$/, "", rhs)
                    val = rhs
                    found = 1
                }
            }
        }
        END {
            if (found && length(val) > 0) {
                print val
                exit 0
            }
            exit 1
        }
    ' "$config_file"
}

upsert_config_key() {
    local config_file="$1"
    local key="$2"
    local value="$3"

    local current_val=""
    current_val="$(read_config_key "$config_file" "$key" || true)"

    if [[ "$current_val" == "$value" ]]; then
        printf "  ✅  %s = %s is already set\n" "$key" "$value"
        return 0
    fi

    local tmp_file="${config_file}.tmp.$$"
    trap 'rm -f "$tmp_file"' EXIT

    if awk -v k="$key" '
        /^[[:space:]]*#/ { next }
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            eq = index(line, "=")
            if (eq > 0) {
                lhs = substr(line, 1, eq - 1)
                sub(/[[:space:]]+$/, "", lhs)
                if (lhs == k) { found = 1; exit 0 }
            }
        }
        END { exit (found ? 0 : 1) }
    ' "$config_file"; then
        awk -v k="$key" -v v="$value" '
            /^[[:space:]]*#/ { print; next }
            {
                line = $0
                sub(/^[[:space:]]+/, "", line)
                eq = index(line, "=")
                if (eq > 0) {
                    lhs = substr(line, 1, eq - 1)
                    sub(/[[:space:]]+$/, "", lhs)
                    if (lhs == k) {
                        if (!replaced) {
                            print k " = " v
                            replaced = 1
                        }
                        next
                    }
                }
                print
            }
        ' "$config_file" > "$tmp_file"
        mv "$tmp_file" "$config_file"
        trap - EXIT
        printf "  ✅  Updated %s = %s (was %s)\n" "$key" "$value" "${current_val:-unset}"
    else
        cp "$config_file" "$tmp_file"
        if [[ -s "$tmp_file" && "$(tail -c 1 "$tmp_file" | wc -l | tr -d ' ')" -eq 0 ]]; then
            printf '\n' >> "$tmp_file"
        fi
        printf '%s = %s\n' "$key" "$value" >> "$tmp_file"
        mv "$tmp_file" "$config_file"
        trap - EXIT
        printf "  ✅  Added %s = %s\n" "$key" "$value"
    fi
}

install_ghostty() {
    echo "==> Checking Ghostty installation..."
    local bin=""
    if bin="$(find_ghostty_bin)"; then
        printf "  ✅  Ghostty is already installed (%s)\n" "$bin"
        return 0
    fi

    if command -v brew &>/dev/null; then
        echo "  → Installing Ghostty via Homebrew Cask..."
        brew install --cask ghostty
        if bin="$(find_ghostty_bin)"; then
            printf "  ✅  Installed Ghostty (%s)\n" "$bin"
            return 0
        fi
    else
        echo "  ❌  Homebrew not found. Please install Ghostty manually: https://ghostty.org/" >&2
        return 1
    fi
}

configure_ghostty() {
    local size="${1:-$DEFAULT_FONT_SIZE}"
    validate_font_size "$size" || return 1

    local config_file
    config_file="$(resolve_ghostty_config)"

    echo "==> Configuring Ghostty ($config_file)..."

    if [[ ! -f "$config_file" ]]; then
        mkdir -p "$(dirname "$config_file")"
        cat > "$config_file" <<EOF
# Ghostty configuration — managed by toolz (tz tool ghostty)
font-size = ${size}
window-padding-balance = true
window-save-state = always
mouse-hide-while-typing = true
EOF
        printf "  ✅  Created %s\n" "$config_file"
        printf "  ✅  font-size = %s\n" "$size"
        printf "  ✅  window-padding-balance = true\n"
        printf "  ✅  window-save-state = always\n"
        printf "  ✅  mouse-hide-while-typing = true\n"
        return 0
    fi

    upsert_config_key "$config_file" "font-size" "$size"
    upsert_config_key "$config_file" "window-padding-balance" "true"
    upsert_config_key "$config_file" "window-save-state" "always"
    upsert_config_key "$config_file" "mouse-hide-while-typing" "true"
}

check_ghostty() {
    local expected_size="${1:-}"
    local ok=1

    echo "==> Checking Ghostty installation & configuration..."
    local bin=""
    if bin="$(find_ghostty_bin)"; then
        printf "  ✅  Ghostty installed (%s)\n" "$bin"
    else
        echo "  ❌  Ghostty not found — run: rigz tool ghostty -i"
        ok=0
    fi

    local config_file
    config_file="$(resolve_ghostty_config)"
    if [[ ! -f "$config_file" ]]; then
        printf "  ❌  Ghostty config not found at %s — run: rigz tool ghostty\n" "$config_file"
        return 1
    fi

    printf "  ✅  Found Ghostty config: %s\n" "$config_file"

    local current_size=""
    if current_size="$(read_config_key "$config_file" "font-size")"; then
        if [[ -n "$expected_size" && "$current_size" != "$expected_size" ]]; then
            printf "  ❌  font-size is %s (expected %s) — run: rigz tool ghostty -f %s\n" "$current_size" "$expected_size" "$expected_size"
            ok=0
        else
            printf "  ✅  font-size = %s\n" "$current_size"
        fi
    else
        printf "  ❌  font-size is not configured in %s — run: rigz tool ghostty\n" "$config_file"
        ok=0
    fi

    local entry key expected actual
    for entry in \
        "window-padding-balance:true" \
        "window-save-state:always" \
        "mouse-hide-while-typing:true"
    do
        key="${entry%%:*}"
        expected="${entry#*:}"
        actual="$(read_config_key "$config_file" "$key" || true)"
        if [[ "$actual" == "$expected" ]]; then
            printf "  ✅  %s = %s\n" "$key" "$actual"
        else
            printf "  ❌  %s is %s (expected %s) — run: rigz tool ghostty\n" "$key" "${actual:-unset}" "$expected"
            ok=0
        fi
    done

    [[ "$ok" -eq 1 ]]
}

do_install=0
do_check=0
do_font=0
font_size=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--install)
            do_install=1
            shift
            ;;
        -c|--check)
            do_check=1
            shift
            ;;
        -f|--font-size|-s|--size)
            do_font=1
            if [[ $# -ge 2 && "$2" != -* ]]; then
                font_size="$2"
                shift 2
            else
                font_size="$DEFAULT_FONT_SIZE"
                shift
            fi
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        -*)
            echo "❌ Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
        *)
            do_font=1
            font_size="$1"
            shift
            ;;
    esac
done

if [[ "$do_install" -eq 0 && "$do_check" -eq 0 && "$do_font" -eq 0 ]]; then
    do_font=1
    font_size="$DEFAULT_FONT_SIZE"
fi

rc=0
ran_step=0

if [[ "$do_install" -eq 1 ]]; then
    install_ghostty || rc=1
    ran_step=1
fi

if [[ "$do_font" -eq 1 && "$do_check" -eq 0 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    configure_ghostty "${font_size:-$DEFAULT_FONT_SIZE}" || rc=1
    ran_step=1
fi

if [[ "$do_check" -eq 1 ]]; then
    [[ "$ran_step" -eq 1 ]] && echo
    check_ghostty "$font_size" || rc=1
fi

exit "$rc"
