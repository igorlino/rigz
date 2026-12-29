#!/usr/bin/env bash
# bootstrap/bootstrap.sh — prepare a new Mac for toolz, in this order:
#   1. Xcode Command Line Tools (git, compilers; Homebrew needs them)
#   2. Homebrew, with its shellenv in ~/.zprofile so login shells put Homebrew before /bin
#   3. bash 5, the CLI prerequisites of `rigz setup` and `rigz doctor`, and rigz itself
#   4. with -b, everything in modules/apps/data/Brewfile.macos (Mac App Store apps need a terminal and a sign-in)
#   5. rigz setup, when the binary is on PATH
#
# This script is the one place that runs on the stock /bin/bash 3.2: installing bash 5 is its job,
# so it does not source lib/require-bash.sh and must not use bash 4+ syntax (no mapfile,
# no associative arrays, no empty "${arr[@]}" under set -u). Every step checks first, so it is
# safe to re-run. Run it as: /bin/bash bootstrap/bootstrap.sh
#
# It runs from a checkout, from the binary (rigz bootstrap), and alone as a file of a release.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# The one script that computes these two paths: it runs before rigz is installed, and the
# scripts it starts expect them. A script that was downloaded alone has no modules beside it:
# rigz then runs the modules that the binary holds.
if [ -d "$ROOT/modules" ] && [ -d "$ROOT/lib" ]; then
    export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
fi
ZPROFILE="$HOME/.zprofile"
# Formulas and casks the toolz scripts need before anything else (doctor checks the rest).
PREREQ_FORMULAS="bash just jq rumdl shellcheck igorlino/tap/justz igorlino/tap/rigz"
PREREQ_CASKS="1password-cli"
# Homebrew trusts one formula of a tap, never the whole tap.
RIGZ_INSTALL_HINT="brew trust --formula igorlino/tap/rigz && brew install igorlino/tap/rigz"
# The installer of Homebrew: a commit of Homebrew/install, and the sha256 of its install.sh.
# modules/tool-wsl/data/downloads.json holds the same pin; change both together.
BREW_INSTALL_COMMIT="1df8e3f87f3a84ebc3ec2ebde1e17fcd44909b68"
BREW_INSTALL_SHA256="1a3e980f037257256f665a6dd3a67091d6f760e62459ea73c1bbd2e454c6530b"

show_usage() {
    cat <<'EOF'
Usage: rigz bootstrap [OPTIONS]     (on a new Mac: /bin/bash bootstrap/bootstrap.sh)

Prepare a new Mac for toolz: Xcode Command Line Tools, Homebrew on PATH (~/.zprofile),
bash 5 and the CLI prerequisites (bash, just, jq, rumdl, shellcheck, justz, 1password-cli), rigz itself, then rigz setup.

Options:
  -b, --bundle    Also install everything in modules/apps/data/Brewfile.macos (Mac App Store apps are skipped
                  without a terminal; install them later with: rigz apps install -s mas)
  -n, --dry-run   Print each step without running it
  -h, --help      Show this help message

Steps that need you (a GUI dialog, a password, or a sign-in) are listed at the end.
EOF
}

dry_run=0 bundle=0
while [ $# -gt 0 ]; do
    case "$1" in
        -b|--bundle) bundle=1 ;;
        -n|--dry-run) dry_run=1 ;;
        -h|--help) show_usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; show_usage >&2; exit 2 ;;
    esac
    shift
done

run() {
    if [ "$dry_run" -eq 1 ]; then
        printf '  [dry-run] %s\n' "$*"
        return 0
    fi
    "$@"
}

if [ "$(uname -s)" != "Darwin" ]; then
    echo "❌ bootstrap is for macOS (this is $(uname -s))." >&2
    exit 1
fi

echo "==> [1/5] Xcode Command Line Tools..."
if xcode-select -p >/dev/null 2>&1; then
    echo "  ✅  installed ($(xcode-select -p))"
else
    run xcode-select --install || true
    echo "  ⏸️   A dialog asks to install the Command Line Tools. Finish it, then re-run this script."
    [ "$dry_run" -eq 1 ] || exit 1
fi

echo "==> [2/5] Homebrew..."
brew_bin=""
for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$b" ]; then brew_bin="$b"; break; fi
done
if [ -z "$brew_bin" ]; then
    # The official installer asks for your password (sudo), so it needs a terminal.
    if [ ! -t 0 ] && [ "$dry_run" -eq 0 ]; then
        echo "  ❌  Homebrew is missing and its installer needs a terminal (sudo). Run this script in a terminal." >&2
        exit 1
    fi
    # The installer is downloaded, checked against its pinned sha256, and only then run.
    if [ "$dry_run" -eq 1 ]; then
        printf '  [dry-run] download install.sh of Homebrew/install at %s, check its sha256, run it\n' "$BREW_INSTALL_COMMIT"
    else
        brew_installer="$(mktemp)"
        curl -fsSL -o "$brew_installer" "https://raw.githubusercontent.com/Homebrew/install/$BREW_INSTALL_COMMIT/install.sh"
        if [ "$(shasum -a 256 "$brew_installer" | cut -d' ' -f1)" != "$BREW_INSTALL_SHA256" ]; then
            rm -f "$brew_installer"
            echo "  ❌  The Homebrew installer does not match its pinned sha256; nothing was run." >&2
            exit 1
        fi
        /bin/bash "$brew_installer"
        rm -f "$brew_installer"
    fi
    for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [ -x "$b" ]; then brew_bin="$b"; break; fi
    done
    if [ -z "$brew_bin" ]; then
        [ "$dry_run" -eq 1 ] && brew_bin="/opt/homebrew/bin/brew"
        [ -n "$brew_bin" ] || { echo "  ❌  Homebrew install did not leave a brew binary." >&2; exit 1; }
    fi
else
    echo "  ✅  installed ($brew_bin)"
fi
shellenv_line="eval \"\$($brew_bin shellenv)\""
if grep -qs 'brew shellenv' "$ZPROFILE"; then
    echo "  ✅  ~/.zprofile already loads brew shellenv"
else
    if [ "$dry_run" -eq 1 ]; then
        printf '  [dry-run] append to %s: %s\n' "$ZPROFILE" "$shellenv_line"
    else
        printf '\n# Homebrew first on PATH (added by toolz bootstrap)\n%s\n' "$shellenv_line" >>"$ZPROFILE"
        echo "  ✅  Added brew shellenv to ~/.zprofile"
    fi
fi
# This process needs it too: the rest of the script uses Homebrew's bash and tools.
if [ -x "$brew_bin" ]; then
    eval "$("$brew_bin" shellenv)"
fi

echo "==> [3/5] bash 5 and CLI prerequisites..."
for f in $PREREQ_FORMULAS; do
    name="${f##*/}"
    if [ -x "$brew_bin" ] && "$brew_bin" list --formula "$name" >/dev/null 2>&1; then
        echo "  ✅  $name"
    elif [ "$name" = rigz ] && command -v rigz >/dev/null 2>&1; then
        # A developer of rigz has a binary of their own on PATH; it is not replaced.
        echo "  ✅  rigz ($(command -v rigz), not from Homebrew)"
    else
        # Homebrew 7 refuses a formula from an untrusted tap (owner/tap/name): trust only this
        # formula, never the whole tap. An older brew without `brew trust` loads any tap.
        case "$f" in
            */*/*)
                if [ "$dry_run" -eq 1 ] || "$brew_bin" trust --help >/dev/null 2>&1; then
                    run "$brew_bin" trust --formula "$f"
                fi
                ;;
        esac
        run "$brew_bin" install "$f"
    fi
done
for c in $PREREQ_CASKS; do
    if [ -x "$brew_bin" ] && "$brew_bin" list --cask "$c" >/dev/null 2>&1; then
        echo "  ✅  $c"
    else
        run "$brew_bin" install --cask "$c"
    fi
done
new_bash="$(dirname -- "$brew_bin")/bash"
if [ "$dry_run" -eq 0 ] && ! "$new_bash" -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]' 2>/dev/null; then
    echo "  ❌  $new_bash is not bash 5+ after install." >&2
    exit 1
fi

echo "==> [4/5] modules/apps/data/Brewfile.macos..."
if [ "$bundle" -eq 1 ]; then
    # The bundle is a command of the binary. It skips the Mac App Store lines when there is no
    # terminal or you skip the sign-in.
    if command -v rigz >/dev/null 2>&1; then
        run rigz apps bundle -i
    else
        echo "  ⏭️   rigz is not on PATH yet. Install it ($RIGZ_INSTALL_HINT), then run: rigz apps bundle -i"
    fi
else
    echo "  ⏭️   skipped (add -b, or later: rigz apps bundle -i)"
fi

echo "==> [5/5] rigz setup..."
# setup is a command of the binary, which step 3 installed. In a dry run nothing was installed,
# so a new machine can be without it at this point.
if command -v rigz >/dev/null 2>&1; then
    run rigz setup
else
    echo "  ⏭️   rigz is not on PATH yet. Install it ($RIGZ_INSTALL_HINT), then run: rigz setup"
fi

cat <<'EOF'

==> Done. Steps left for you (they need a GUI, a password, or a sign-in):
  1. Open a new terminal (or run: exec zsh -l) so Homebrew is first on PATH.
  2. 1Password: install the desktop app (https://1password.com/downloads/mac), sign in, then turn
     on Settings > Developer > Integrate with 1Password CLI. Check it with: rigz tool op -c
  3. Docker Desktop: open it once, accept the licence, and approve the privileged helper.
  4. App Store: sign in, then in a terminal: rigz apps install -s mas
  5. Check everything: rigz doctor
EOF
