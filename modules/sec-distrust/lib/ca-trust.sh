#!/usr/bin/env bash
# modules/sec-distrust/lib/ca-trust.sh
# Reusable CA trust helpers: PEM fingerprinting, bundle search and stripping by
# SHA-256, pinned certificate files, macOS keychain deny settings, and live TLS
# probes. Helpers print data, not status lines; callers own the output.

CA_TRUST_OPENSSL="${CA_TRUST_OPENSSL:-/usr/bin/openssl}"
[[ -x "$CA_TRUST_OPENSSL" ]] || CA_TRUST_OPENSSL="openssl"

# Uppercase hex SHA-256 of the first certificate in a PEM file.
pem_sha256() {
    "$CA_TRUST_OPENSSL" x509 -in "$1" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':'
}

# Uppercase hex SHA-1 (the form `security find-certificate -Z` prints).
pem_sha1() {
    "$CA_TRUST_OPENSSL" x509 -in "$1" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':'
}

# Write each certificate block of a bundle to <dir>/<n>.pem (1-based).
pem_split() {
    local bundle="$1" dir="$2"
    awk -v d="$dir" '
        /-----BEGIN CERTIFICATE-----/ { n++; inb = 1 }
        inb { print > (d "/" n ".pem") }
        /-----END CERTIFICATE-----/ { inb = 0; close(d "/" n ".pem") }
    ' "$bundle"
}

# Print the 1-based index of each certificate in a bundle whose SHA-256 is one of the given fingerprints.
pem_bundle_find() {
    local bundle="$1" tmp f fp want
    shift
    tmp="$(mktemp -d)"
    pem_split "$bundle" "$tmp"
    for f in "$tmp"/*.pem; do
        [[ -e "$f" ]] || continue
        fp="$(pem_sha256 "$f" 2>/dev/null || true)"
        for want in "$@"; do
            [[ "$fp" == "$want" ]] && basename "$f" .pem
        done
    done | sort -n
    rm -rf "$tmp"
}

# Commands that write beside a bundle or to the trust settings of the system run through
# pem_as_root. Here it runs them as they are. A script that edits a file of the system defines it
# again (distrust.sh: run_elevated), so that the script itself never runs as root.
pem_as_root() { "$@"; }

# pem_bundle_plan <bundle> <out> <fingerprint>...: write to <out> the bundle without the
# certificates that match the SHA-256 fingerprints, keeping every other line. Changes nothing else.
# Prints "<before> <after>" certificate counts; returns 1 if nothing matched,
# 2 if the counts do not add up (<out> is then removed).
pem_bundle_plan() {
    local bundle="$1" tmp="$2" drops before after
    shift 2
    drops="$(pem_bundle_find "$bundle" "$@")"
    [[ -n "$drops" ]] || return 1
    awk -v drops="$(tr '\n' ' ' <<<"$drops")" '
        BEGIN { split(drops, a, " "); for (i in a) skip[a[i]] = 1 }
        /-----BEGIN CERTIFICATE-----/ { n++; if (n in skip) dropping = 1 }
        !dropping { print }
        /-----END CERTIFICATE-----/ { dropping = 0 }
    ' "$bundle" >"$tmp"
    before="$(grep -c 'BEGIN CERTIFICATE' "$bundle")"
    after="$(grep -c 'BEGIN CERTIFICATE' "$tmp")"
    if [[ $((before - after)) -ne "$(wc -l <<<"$drops" | tr -d ' ')" ]]; then
        rm -f "$tmp"
        return 2
    fi
    printf '%s %s\n' "$before" "$after"
}

# pem_bundle_install <new> <bundle> <backup>: put <new> in the place of the bundle, with the mode
# and the owner of the bundle. Copies the original to <backup> once (first run wins). The new file
# is moved into place from the folder of the bundle, so no reader sees a part of it.
pem_bundle_install() {
    local new="$1" bundle="$2" backup="$3" staged="$2.rigz-new" owner
    [[ -f "$backup" ]] || pem_as_root cp -p "$bundle" "$backup"
    pem_as_root cp "$new" "$staged"
    pem_as_root chmod "$(stat -c '%a' "$bundle" 2>/dev/null || stat -f '%Lp' "$bundle")" "$staged"
    owner="$(stat -c '%u:%g' "$bundle" 2>/dev/null || stat -f '%u:%g' "$bundle")"
    [[ "${owner%%:*}" == "$(id -u)" ]] || pem_as_root chown "$owner" "$staged"
    pem_as_root mv "$staged" "$bundle"
}

# Remove certificates matching the given SHA-256 fingerprints from a bundle in place:
# pem_bundle_plan, then pem_bundle_install. Prints "<before> <after>" certificate counts;
# returns 1 if nothing matched, 2 if the counts do not add up (bundle left unchanged).
pem_bundle_strip() {
    local bundle="$1" backup="$2" new counts rc=0
    shift 2
    new="$(mktemp)"
    counts="$(pem_bundle_plan "$bundle" "$new" "$@")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        rm -f "$new"
        return "$rc"
    fi
    pem_bundle_install "$new" "$bundle" "$backup"
    rm -f "$new"
    printf '%s\n' "$counts"
}

# Extract a pinned certificate file ("## <SHA-256> <label>" line before each PEM)
# into <dir>/<n>.pem and print "<n>\t<sha256>\t<label>" per certificate.
# Returns 1 (and prints the offending label to stderr) if any PEM does not match its pin.
pinned_pem_extract() {
    local pinned="$1" dir="$2" n fp label
    awk -v d="$dir" '
        /^## / { n++; fp = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); printf "%d\t%s\t%s\n", n, fp, $0 > (d "/index"); next }
        /-----BEGIN CERTIFICATE-----/ { inb = 1 }
        inb && n { print > (d "/" n ".pem") }
        /-----END CERTIFICATE-----/ { inb = 0 }
    ' "$pinned"
    while IFS=$'\t' read -r n fp label; do
        if [[ "$(pem_sha256 "$dir/$n.pem" 2>/dev/null)" != "$fp" ]]; then
            printf 'pin mismatch: %s (%s)\n' "$label" "$fp" >&2
            return 1
        fi
    done <"$dir/index"
    cat "$dir/index"
}

# True if the exact certificate (by SHA-1) is stored in the keychain.
# grep reads all input (no -q): an early exit would SIGPIPE `security` and fail under pipefail.
keychain_has_cert() {
    local keychain="$1" pem="$2"
    security find-certificate -a -Z "$keychain" 2>/dev/null | grep "SHA-1 hash: $(pem_sha1 "$pem")" >/dev/null
}

# Add an admin-domain SSL deny trust setting for a certificate (needs root: pem_as_root).
keychain_deny_ssl() {
    local keychain="$1" pem="$2"
    pem_as_root security add-trusted-cert -d -r deny -p ssl -k "$keychain" "$pem"
}

# Probe one HTTPS host with a curl binary and print accepted|rejected|unreachable.
# A <marker> string, when given, must appear in the body for "accepted".
tls_probe() {
    local curl_bin="$1" host="$2" marker="${3:-}" body rc=0
    body="$("$curl_bin" -sS --connect-timeout 3 --max-time 5 "https://${host}/" </dev/null 2>/dev/null)" || rc=$?
    case "$rc" in
        0)
            if [[ -z "$marker" || "$body" == *"$marker"* ]]; then
                echo "accepted"
            else
                echo "unreachable"
            fi
            ;;
        35|51|58|60|77|83) echo "rejected" ;;
        *) echo "unreachable" ;;
    esac
}
