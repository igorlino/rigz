#!/usr/bin/env bash
# shellcheck disable=SC2059 # color codes in printf formats, as in modules/sec-audit/audit.sh
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

# modules/sec-distrust/distrust.sh
# Distrust the compromised eMudhra G3 hierarchy on macOS across every trust path:
#   1. Keychain (Security.framework: Safari, URLSession, curl SecureTransport):
#      admin-domain SSL deny trust settings for the 18 pinned certificates in
#      modules/sec-distrust/data/emudhra.pem (roots, 8 intermediates, 8 Sectigo cross-signs).
#   2. /etc/ssl/cert.pem (LibreSSL: /usr/bin/curl, git, python3 shipped by Apple).
#      It ignores keychain trust, so the emSign ECC Root CA - G3 and AAA Certificate
#      Services roots are removed from it, matching the Mozilla bundle in Homebrew
#      ca-certificates. /etc -> /private/etc is on the writable Data volume.
#   3. Apple's pip, which verifies against its own vendored certifi copy: a
#      sitecustomize.py line points PIP_CERT at the fixed /etc/ssl/cert.pem.
#      Only under the Command Line Tools; when xcode-select points at Xcode.app,
#      python3 lives in that signed bundle, so the script prints an export instead.
# macOS updates can replace /etc/ssl/cert.pem (27.2 did), so re-run after each one;
# `rigz update sec-distrust` checks for that. --restore puts the original bundle back.

ROOT="$RIGZ_ROOT"

# shellcheck source=modules/sec-distrust/lib/ca-trust.sh
source "$ROOT/modules/sec-distrust/lib/ca-trust.sh"

# This script runs as the user. Each write to a file of the system, and each trust setting, is one
# command that rigz runs as root.
pem_as_root() { run_elevated "$@"; }

DEFAULT_SYS_BUNDLE="/etc/ssl/certs/ca-certificates.crt"
platform_is_macos && DEFAULT_SYS_BUNDLE="/private/etc/ssl/cert.pem"
BUNDLE="${RIGZ_SYS_CERT_PEM:-$DEFAULT_SYS_BUNDLE}"
BACKUP="${BUNDLE}.rigz-orig"
# The old tool kept the copy as <bundle>.tz-orig; where only that one is there, it is the copy.
[[ ! -e "$BACKUP" && -e "${BUNDLE}.tz-orig" ]] && BACKUP="${BUNDLE}.tz-orig"
KEYCHAIN="/Library/Keychains/System.keychain"
PINNED="$ROOT/modules/sec-distrust/data/emudhra.pem"
# The comment at the end is the mark of the line in a file of the system. It keeps the name of
# the old tool, so that a line that the old tool wrote is found and not written twice.
PIP_CERT_LINE='import os; os.environ.setdefault("PIP_CERT", "/etc/ssl/cert.pem")  # tz sec distrust'
CLT_DIR="/Library/Developer/CommandLineTools"
PROBE_MARKER="Your client successfully connected"
PROBE_HOSTS=(
    "dv-g3b-emudhra.we-have-a-problem.com"
    "dv-g3b-aaa-emudhra.we-have-a-problem.com"
    "dv-g3b-noct-emudhra.we-have-a-problem.com"
    "dv-g3b-aaa-noct-emudhra.we-have-a-problem.com"
)

# Roots removed from the LibreSSL bundle (SHA-256).
DROP_FROM_BUNDLE=(
    "86A1ECBA089C4A8D3BBE2734C612BA341D813E043CF9E8A862CD5C57A36BBE6B" # emSign ECC Root CA - G3
    "D7A7A0FB5D7E2731D771E9484EBCDEF71D5F0C3E0A2948782BC83EE0EA699EF4" # AAA Certificate Services
)

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RESET=$'\033[0m'
    BOLD=$'\033[1m'
    RED=$'\033[31m'
    GREEN=$'\033[32m'
    YELLOW=$'\033[33m'
else
    RESET=""
    BOLD=""
    RED=""
    GREEN=""
    YELLOW=""
fi

show_usage() {
    cat <<'EOF'
Usage: rigz sec distrust [OPTIONS]

Distrust the compromised eMudhra G3 CA hierarchy (Oct 2026) on macOS and Ubuntu.

Options:
  -c, --check     Report keychain, bundle, Apple pip, and live probe status (no changes, no sudo)
  -r, --restore   Restore the original /etc/ssl/cert.pem and remove the Apple pip PIP_CERT line
  -h, --help      Show this help message

Without options, strips the emSign ECC G3 and AAA roots from the system CA
bundle (backed up to <bundle>.rigz-orig), then re-probes. On macOS
(/etc/ssl/cert.pem) it also adds keychain SSL deny settings for 18 pinned
certificates and points Apple's pip at the fixed bundle; re-run after macOS
updates. On Ubuntu (/etc/ssl/certs/ca-certificates.crt) it also disables both
roots in /etc/ca-certificates.conf so ca-certificates upgrades keep them out.
EOF
}

# Apple's python3 stdlib directory, or nothing when the Command Line Tools are
# missing (calling the /usr/bin/python3 shim then pops an install dialog).
apple_python_stdlib() {
    xcode-select -p &>/dev/null || return 0
    /usr/bin/python3 -c 'import sysconfig; print(sysconfig.get_path("stdlib"))' 2>/dev/null || true
}

# True when Apple's python3 is the Command Line Tools copy, which is safe to edit.
# Under Xcode.app it sits inside a signed app bundle that must stay untouched.
is_clt_python() {
    [[ "$1" == "$CLT_DIR/"* ]]
}

print_xcode_pip_hint() {
    printf "  ${YELLOW}⚠️   Apple python3 is inside Xcode.app (%s); not editing the signed bundle${RESET}\n" "$1"
    printf "  ↳ add to ~/.zshrc instead: export PIP_CERT=/etc/ssl/cert.pem\n"
}

probe_system_curl() {
    local ph result failed=0
    if [[ "${RIGZ_SKIP_LIVE_TLS:-0}" == "1" ]]; then
        printf "  ℹ️   skipped (RIGZ_SKIP_LIVE_TLS=1)\n"
        return 0
    fi
    for ph in "${PROBE_HOSTS[@]}"; do
        result="$(tls_probe /usr/bin/curl "$ph" "$PROBE_MARKER")"
        case "$result" in
            accepted) printf "  ${RED}❌  /usr/bin/curl ACCEPTED %s${RESET}\n" "$ph"; failed=1 ;;
            rejected) printf "  ${GREEN}✅  /usr/bin/curl rejected %s${RESET}\n" "$ph" ;;
            *) printf "  ${YELLOW}ℹ️   /usr/bin/curl could not reach %s (offline?)${RESET}\n" "$ph" ;;
        esac
    done
    return "$failed"
}

check_status() {
    local rc=0 tmp n label stdlib drops
    if platform_is_macos; then
        printf "${BOLD}==> Keychain admin trust settings (%s)...${RESET}\n" "$KEYCHAIN"
        tmp="$(mktemp -d)"
        if ! pinned_pem_extract "$PINNED" "$tmp" >/dev/null; then
            rm -rf "$tmp"
            exit 1
        fi
        local missing=0
        while IFS=$'\t' read -r n _ label; do
            if ! keychain_has_cert "$KEYCHAIN" "$tmp/$n.pem"; then
                printf "  ${YELLOW}⚠️   missing  %s${RESET}\n" "$label"
                missing=$((missing + 1))
            fi
        done <"$tmp/index"
        if [[ "$missing" -eq 0 ]]; then
            printf "  ${GREEN}✅  all %s pinned certificates present${RESET}\n" "$(wc -l <"$tmp/index" | tr -d ' ')"
        else
            rc=1
        fi
        rm -rf "$tmp"
    fi

    printf "${BOLD}==> System CA bundle (%s)...${RESET}\n" "$BUNDLE"
    drops="$(pem_bundle_find "$BUNDLE" "${DROP_FROM_BUNDLE[@]}")"
    local capath_links=""
    if [[ "$BUNDLE" == "/etc/ssl/certs/ca-certificates.crt" && -d "/etc/ssl/certs" ]]; then
        capath_links="$(find /etc/ssl/certs -maxdepth 1 \( -lname '*emSign_ECC_Root_CA_-_G3*' -o -lname '*AAA_Certificate_Services*' \) 2>/dev/null || true)"
    fi
    if [[ -n "$drops" ]]; then
        printf "  ${RED}❌  still contains %s distrusted root(s)${RESET}\n" "$(wc -l <<<"$drops" | tr -d ' ')"
        rc=1
    elif [[ -n "$capath_links" ]]; then
        printf "  ${RED}❌  OpenSSL CApath (/etc/ssl/certs) still links distrusted root(s)${RESET}\n"
        rc=1
    else
        printf "  ${GREEN}✅  no distrusted roots${RESET}\n"
    fi
    [[ -f "$BACKUP" ]] && printf "  ℹ️   original kept at %s\n" "$BACKUP"

    if platform_is_macos; then
        printf "${BOLD}==> Apple pip (/usr/bin/python3)...${RESET}\n"
        stdlib="$(apple_python_stdlib)"
        if [[ -z "$stdlib" ]]; then
            printf "  ℹ️   Command Line Tools python3 not installed; skipped\n"
        elif grep -qF "$PIP_CERT_LINE" "$stdlib/sitecustomize.py" 2>/dev/null; then
            printf "  ${GREEN}✅  PIP_CERT -> /etc/ssl/cert.pem (%s/sitecustomize.py)${RESET}\n" "$stdlib"
        elif [[ "${PIP_CERT:-}" == "/etc/ssl/cert.pem" ]]; then
            printf "  ${GREEN}✅  PIP_CERT -> /etc/ssl/cert.pem (shell environment)${RESET}\n"
        elif ! is_clt_python "$stdlib"; then
            print_xcode_pip_hint "$stdlib"
            rc=1
        else
            printf "  ${YELLOW}⚠️   pip uses its vendored certifi copy${RESET}\n"
            rc=1
        fi
    fi

    printf "${BOLD}==> Live probe (/usr/bin/curl)...${RESET}\n"
    probe_system_curl || rc=1
    return "$rc"
}

apply_keychain() {
    local tmp n label
    printf "${BOLD}==> Adding SSL deny trust settings to %s...${RESET}\n" "$KEYCHAIN"
    tmp="$(mktemp -d)"
    if ! pinned_pem_extract "$PINNED" "$tmp" >/dev/null; then
        rm -rf "$tmp"
        printf "  ${RED}❌  %s failed pin verification; nothing changed${RESET}\n" "$PINNED" >&2
        exit 1
    fi
    while IFS=$'\t' read -r n _ label; do
        keychain_deny_ssl "$KEYCHAIN" "$tmp/$n.pem"
        printf "  ${GREEN}✅  deny ssl  %s${RESET}\n" "$label"
    done <"$tmp/index"
    rm -rf "$tmp"
}

apply_bundle() {
    local counts rc=0 new
    printf "${BOLD}==> Removing distrusted roots from %s...${RESET}\n" "$BUNDLE"
    # The new bundle is made in a file of the user; only its move into place runs as root, and
    # outside a command substitution, so that rigz can ask in the terminal.
    new="$(mktemp)"
    counts="$(pem_bundle_plan "$BUNDLE" "$new" "${DROP_FROM_BUNDLE[@]}")" || rc=$?
    case "$rc" in
        0)
            pem_bundle_install "$new" "$BUNDLE" "$BACKUP"
            rm -f "$new"
            printf "  ${GREEN}✅  removed roots (%s -> %s certificates); original at %s${RESET}\n" "${counts% *}" "${counts#* }" "$BACKUP"
            ;;
        1)
            rm -f "$new"
            printf "  ${GREEN}✅  already clean${RESET}\n"
            ;;
        *)
            rm -f "$new"
            printf "  ${RED}❌  unexpected certificate count; bundle left unchanged${RESET}\n" >&2
            exit 1
            ;;
    esac
    if [[ "$BUNDLE" == "/etc/ssl/certs/ca-certificates.crt" && -d "/etc/ssl/certs" ]]; then
        local link removed_links=0
        while IFS= read -r link; do
            [[ -z "$link" ]] && continue
            pem_as_root rm -f "$link"
            removed_links=$((removed_links + 1))
        done < <(find /etc/ssl/certs -maxdepth 1 \( -lname '*emSign_ECC_Root_CA_-_G3*' -o -lname '*AAA_Certificate_Services*' \) 2>/dev/null || true)
        if [[ -f /etc/ca-certificates.conf ]]; then
            pem_as_root sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3\.crt$|!mozilla/emSign_ECC_Root_CA_-_G3.crt|' \
                   -e 's|^mozilla/AAA_Certificate_Services\.crt$|!mozilla/AAA_Certificate_Services.crt|' /etc/ca-certificates.conf
        fi
        if [[ "$removed_links" -gt 0 ]]; then
            printf "  ${GREEN}✅  removed %d OpenSSL CApath symlink(s) from /etc/ssl/certs${RESET}\n" "$removed_links"
        fi
    fi
}

# write_system_file <file> <text>: make the file hold the text (mode 644), or remove it when the
# text is empty. The text is written to a file of the user, and root copies it into place.
write_system_file() {
    local file="$1" text="$2" tmp
    text="$(sed '/./,$!d' <<<"$text")"
    if [[ -z "$text" ]]; then
        pem_as_root rm -f "$file"
        return 0
    fi
    tmp="$(mktemp)"
    printf '%s\n' "$text" >"$tmp"
    pem_as_root cp "$tmp" "$file"
    pem_as_root chmod 644 "$file"
    rm -f "$tmp"
}

apply_apple_pip() {
    local stdlib file
    printf "${BOLD}==> Pointing Apple pip at /etc/ssl/cert.pem...${RESET}\n"
    stdlib="$(apple_python_stdlib)"
    if [[ -z "$stdlib" ]]; then
        printf "  ℹ️   Command Line Tools python3 not installed; skipped\n"
        return 0
    fi
    if ! is_clt_python "$stdlib"; then
        print_xcode_pip_hint "$stdlib"
        return 0
    fi
    file="$stdlib/sitecustomize.py"
    if grep -qF "$PIP_CERT_LINE" "$file" 2>/dev/null; then
        printf "  ${GREEN}✅  already set (%s)${RESET}\n" "$file"
        return 0
    fi
    write_system_file "$file" "$(cat "$file" 2>/dev/null || true)"$'\n'"$PIP_CERT_LINE"
    printf "  ${GREEN}✅  PIP_CERT set in %s${RESET}\n" "$file"
}

restore_all() {
    local stdlib file
    if [[ -f "$BACKUP" ]]; then
        pem_as_root cp -p "$BACKUP" "$BUNDLE"
        pem_as_root rm -f "$BACKUP"
        printf "  ${GREEN}✅  restored %s${RESET}\n" "$BUNDLE"
    else
        printf "  ${YELLOW}⚠️   no backup at %s; bundle unchanged${RESET}\n" "$BACKUP"
    fi
    if [[ "$BUNDLE" == "/etc/ssl/certs/ca-certificates.crt" && -f /etc/ca-certificates.conf ]]; then
        pem_as_root sed -i -e 's|^!mozilla/emSign_ECC_Root_CA_-_G3\.crt$|mozilla/emSign_ECC_Root_CA_-_G3.crt|' \
               -e 's|^!mozilla/AAA_Certificate_Services\.crt$|mozilla/AAA_Certificate_Services.crt|' /etc/ca-certificates.conf
        if command -v update-ca-certificates &>/dev/null; then
            pem_as_root update-ca-certificates >/dev/null 2>&1 || true
        fi
    fi
    stdlib="$(apple_python_stdlib)"
    file="$stdlib/sitecustomize.py"
    if [[ -n "$stdlib" ]] && is_clt_python "$stdlib" && grep -qF "$PIP_CERT_LINE" "$file" 2>/dev/null; then
        write_system_file "$file" "$(grep -vF "$PIP_CERT_LINE" "$file" || true)"
        printf "  ${GREEN}✅  removed PIP_CERT line from %s${RESET}\n" "$file"
    fi
    printf "  ℹ️   keychain deny settings kept; remove one with: sudo security remove-trusted-cert -d <cert.pem>\n"
}

# Says what needs root, and gets the right to it before the first change: a run that cannot get
# it stops here with exit 3, and not after a part of the changes.
require_root() {
    printf "Needs root: rigz runs each write as root (%s, admin trust settings, and Apple python sitecustomize.py).\n" "$BUNDLE"
    run_elevated true
}

main() {
    local mode="apply"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -c|--check) mode="check" ;;
            -r|--restore) mode="restore" ;;
            -h|--help) show_usage; exit 0 ;;
            *) printf "${RED}❌  unknown option: %s${RESET}\n" "$1" >&2; show_usage >&2; exit 2 ;;
        esac
        shift
    done

    case "$mode" in
        check)
            check_status
            ;;
        restore)
            require_root
            restore_all
            ;;
        apply)
            require_root
            platform_is_macos && apply_keychain
            apply_bundle
            platform_is_macos && apply_apple_pip
            printf "${BOLD}==> Verifying...${RESET}\n"
            probe_system_curl
            printf "  ↳ then: rigz sec audit -t\n"
            ;;
    esac
}

main "$@"
