#!/usr/bin/env bash
# bootstrap/bootstrap.sh — prepare a new Mac or a new Linux (a server, a container, WSL2) for
# rigz, in this order:
#   1. What Homebrew needs: the Xcode Command Line Tools on macOS; git, curl and a compiler on Linux
#   2. Homebrew, with its shellenv in ~/.zprofile (and ~/.profile on Linux) so login shells find it
#   3. bash 5, the CLI prerequisites of `rigz setup` and `rigz doctor`, and rigz itself
#   4. with -b, everything in the Brewfile of this system (Mac App Store apps need a terminal and a sign-in)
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
# Formulas and casks the scripts of rigz need before anything else (doctor checks the rest).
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
Usage: rigz bootstrap [OPTIONS] [module or group ...]
       (on a new machine: /bin/bash bootstrap/bootstrap.sh)

Prepare a new Mac or a new Linux (a server, a container, WSL2) for rigz: what Homebrew needs
(the Xcode Command Line Tools; on Linux git, curl and a compiler), Homebrew on PATH, bash 5 and
the CLI prerequisites (bash, just, jq, rumdl, shellcheck, justz; on macOS 1password-cli), rigz
itself, then rigz setup.

Options:
  -b, --bundle    Also install everything in the Brewfile of this system (Mac App Store apps are skipped
                  without a terminal; install them later with: rigz apps install -s mas)
  -o, --overlay <folder or git address>
                  Add this overlay before rigz setup: rigz shows what it brings and asks you once.
                  Without a terminal it is not added, and the command to add it is printed
  -n, --dry-run   Print each step without running it
  -h, --help      Show this help message

A word limits the last step, rigz setup, to one module or to the modules of a group, as a
container needs it: rigz bootstrap core tool-git ai-skills

Steps that need you (a GUI dialog, a password, or a sign-in) are listed at the end.
EOF
}

dry_run=0 bundle=0 setup_words="" overlay=""
while [ $# -gt 0 ]; do
    case "$1" in
        -b|--bundle) bundle=1 ;;
        -n|--dry-run) dry_run=1 ;;
        -o|--overlay)
            # One folder or one address, and never a flag for rigz.
            case "${2:-}" in
                "" | -*) echo "$1 needs a folder or a git address" >&2; exit 2 ;;
            esac
            overlay="$2"
            shift
            ;;
        -h|--help) show_usage; exit 0 ;;
        -*) echo "Unknown argument: $1" >&2; show_usage >&2; exit 2 ;;
        *)
            # A module or a group for rigz setup: one plain word, as an id is.
            case "$1" in
                *[!a-z0-9-]* | "") echo "Not a module or a group: $1" >&2; exit 2 ;;
            esac
            setup_words="$setup_words $1"
            ;;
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

# This script runs before rigz and its library are there, so it asks the system itself.
case "$(uname -s)" in
    Darwin) system=macos ;;
    Linux) system=linux ;;
    *)
        echo "❌ bootstrap is for macOS and Linux (this is $(uname -s))." >&2
        exit 1
        ;;
esac
if [ "$system" = macos ]; then
    brew_places="/opt/homebrew/bin/brew /usr/local/bin/brew"
else
    brew_places="/home/linuxbrew/.linuxbrew/bin/brew $HOME/.linuxbrew/bin/brew"
fi
# RIGZ_BREW_PLACES, when it names folders (separated by ":", none with a space), replaces the
# places, as for the scripts of rigz (lib/common.sh). A test names the folder of its own brew:
# the Homebrew of the machine would answer for the machine, where rigz can be installed already.
# This script needs a Homebrew, so an empty value leaves the places as they are.
if [ -n "${RIGZ_BREW_PLACES:-}" ]; then
    brew_places=""
    old_ifs="$IFS"
    IFS=:
    for place in $RIGZ_BREW_PLACES; do
        [ -n "$place" ] && brew_places="$brew_places $place/brew"
    done
    IFS="$old_ifs"
    brew_places="${brew_places# }"
fi

# can_ask_root: a terminal, where sudo can ask for the password, or a sudo that asks nothing, as
# a CI runner and a dev container have.
can_ask_root() {
    # A probe that changes nothing, in the script that runs before the library of rigz is there.
    [ -t 0 ] || sudo -n true 2>/dev/null # idiom-ok: no-sudo-in-scripts
}

# sha256_of <file>: macOS has shasum, and a small Linux has only sha256sum.
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

if [ "$system" = macos ]; then
    echo "==> [1/5] Xcode Command Line Tools..."
    if xcode-select -p >/dev/null 2>&1; then
        echo "  ✅  installed ($(xcode-select -p))"
    else
        run xcode-select --install || true
        echo "  ⏸️   A dialog asks to install the Command Line Tools. Finish it, then re-run this script."
        [ "$dry_run" -eq 1 ] || exit 1
    fi
else
    echo "==> [1/5] What Homebrew needs: git, curl, a compiler..."
    missing=""
    for tool in git curl gcc make file ps; do
        command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
    done
    if [ -z "$missing" ]; then
        echo "  ✅  installed"
    else
        # The packages of Homebrew's own instructions for Debian and Ubuntu.
        apt_line="apt-get install -y build-essential procps curl file git"
        if ! command -v apt-get >/dev/null 2>&1; then
            echo "  ❌  Missing:$missing. Install them with the package manager of this system, then re-run this script." >&2
            [ "$dry_run" -eq 1 ] || exit 1
        elif [ "$(id -u)" -eq 0 ]; then
            run apt-get update
            # shellcheck disable=SC2086  # the words of the line are the arguments
            run $apt_line
        elif [ "$dry_run" -eq 1 ] || can_ask_root; then
            run sudo apt-get update
            # shellcheck disable=SC2086  # the words of the line are the arguments
            run sudo $apt_line
        else
            echo "  ❌  Missing:$missing. They need root and this run has no terminal. Run: sudo $apt_line" >&2
            exit 1
        fi
    fi
fi

echo "==> [2/5] Homebrew..."
brew_bin=""
for b in $brew_places; do
    if [ -x "$b" ]; then brew_bin="$b"; break; fi
done
if [ -z "$brew_bin" ]; then
    # The official installer asks for your password (sudo), so it needs a terminal. As root, in
    # a container, it asks nothing.
    # It needs no root at all when the folder above its place is ours already, as a dev
    # container Feature prepares it.
    brew_parent="${brew_places%%/.linuxbrew/*}"
    if [ "$dry_run" -eq 0 ] && [ "$(id -u)" -ne 0 ] && ! { [ "$system" = linux ] && [ -d "$brew_parent" ] && [ -w "$brew_parent" ]; } && ! can_ask_root; then
        echo "  ❌  Homebrew is missing and its installer needs a terminal (sudo). Run this script in a terminal." >&2
        exit 1
    fi
    # The installer is downloaded, checked against its pinned sha256, and only then run.
    if [ "$dry_run" -eq 1 ]; then
        printf '  [dry-run] download install.sh of Homebrew/install at %s, check its sha256, run it\n' "$BREW_INSTALL_COMMIT"
    else
        brew_installer="$(mktemp)"
        curl -fsSL -o "$brew_installer" "https://raw.githubusercontent.com/Homebrew/install/$BREW_INSTALL_COMMIT/install.sh"
        if [ "$(sha256_of "$brew_installer")" != "$BREW_INSTALL_SHA256" ]; then
            rm -f "$brew_installer"
            echo "  ❌  The Homebrew installer does not match its pinned sha256; nothing was run." >&2
            exit 1
        fi
        if [ -t 0 ]; then
            /bin/bash "$brew_installer"
        else
            NONINTERACTIVE=1 /bin/bash "$brew_installer"
        fi
        rm -f "$brew_installer"
    fi
    for b in $brew_places; do
        if [ -x "$b" ]; then brew_bin="$b"; break; fi
    done
    if [ -z "$brew_bin" ]; then
        [ "$dry_run" -eq 1 ] && brew_bin="${brew_places%% *}"
        [ -n "$brew_bin" ] || { echo "  ❌  Homebrew install did not leave a brew binary." >&2; exit 1; }
    fi
else
    echo "  ✅  installed ($brew_bin)"
fi
shellenv_line="eval \"\$($brew_bin shellenv)\""
# zsh reads ~/.zprofile at login. On Linux the login shell is often bash, which reads ~/.profile.
profiles="$ZPROFILE"
[ "$system" = linux ] && profiles="$profiles $HOME/.profile"
for profile in $profiles; do
    shown="${profile/#$HOME/\~}"
    if grep -qs 'brew shellenv' "$profile"; then
        echo "  ✅  $shown already loads brew shellenv"
    elif [ "$dry_run" -eq 1 ]; then
        printf '  [dry-run] append to %s: %s\n' "$profile" "$shellenv_line"
    else
        printf '\n# Homebrew first on PATH (added by the bootstrap of rigz)\n%s\n' "$shellenv_line" >>"$profile"
        echo "  ✅  Added brew shellenv to $shown"
    fi
done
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
# A cask is an app of macOS. On Linux the 1Password CLI comes from 1Password; see the last lines.
[ "$system" = macos ] || PREREQ_CASKS=""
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

echo "==> [4/5] modules/apps/data/Brewfile.$system..."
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
    if [ -n "$overlay" ]; then
        # rigz shows what the overlay brings and asks: the approval is the person's, so no
        # flag of this script answers it. Declined or without a terminal, the setup goes on.
        if [ "$dry_run" -eq 1 ]; then
            run rigz overlay add "$overlay"
        elif ! rigz overlay add "$overlay"; then
            echo "  ⏭️   The overlay was not added. Later, in a terminal: rigz overlay add $overlay && rigz setup"
        fi
    fi
    # shellcheck disable=SC2086  # the words are the arguments
    run rigz setup $setup_words
else
    echo "  ⏭️   rigz is not on PATH yet. Install it ($RIGZ_INSTALL_HINT), then run: rigz setup"
    [ -z "$overlay" ] || echo "       Then add the overlay: rigz overlay add $overlay"
fi

if [ "$system" = linux ]; then
    cat <<'EOF'

==> Done. Steps left for you:
  1. Open a new terminal (or run: exec "$SHELL" -l) so Homebrew is on PATH.
  2. 1Password CLI, when you use it: https://developer.1password.com/docs/cli/get-started/
     A server signs in with a service account (OP_SERVICE_ACCOUNT_TOKEN). Check it with: rigz tool op -c
  3. Check everything: rigz doctor
EOF
    exit 0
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
