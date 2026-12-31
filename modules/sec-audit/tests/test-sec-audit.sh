#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$REPO_ROOT" RIGZ_LIB="$REPO_ROOT/lib"

passed=0
failed=0

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        passed=$((passed + 1))
        printf "  ✔ %s\n" "$desc"
    else
        failed=$((failed + 1))
        printf "  ✖ %s\n    expected: '%s'\n    actual:   '%s'\n" "$desc" "$expected" "$actual" >&2
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        passed=$((passed + 1))
        printf "  ✔ %s\n" "$desc"
    else
        failed=$((failed + 1))
        printf "  ✖ %s\n    expected to contain: '%s'\n    actual:              '%s'\n" "$desc" "$needle" "$haystack" >&2
    fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

FAKE_HOME="$TMP_DIR/home"
mkdir -p "$FAKE_HOME/projects" "$FAKE_HOME/.config/pip"

CLEAN_PEM="$TMP_DIR/clean-cert.pem"
cat > "$CLEAN_PEM" <<'EOF'
-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
-----END CERTIFICATE-----
EOF

BAD_PEM="$TMP_DIR/bad-cert.pem"
cat > "$BAD_PEM" <<'EOF'
-----BEGIN CERTIFICATE-----
b2dpZXMgTGltaXRlZDEgMB4GA1UEAxMXZW1TaWduIEVDQyBSb290IENBIC0gRzMw
-----END CERTIFICATE-----
EOF

echo "==> Running sec audit TLS/CA unit tests..."

# 1. Clean environment passes
out_clean="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
    RIGZ_SYS_CERT_PEM="$CLEAN_PEM" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="" \
    NODE_TLS_REJECT_UNAUTHORIZED="" PYTHONHTTPSVERIFY="" GIT_SSL_NO_VERIFY="" \
    SSL_CERT_FILE="$CLEAN_PEM" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -t -j)"

assert_eq "clean TLS environment passes" "true" "$(printf '%s' "$out_clean" | jq -r '.ok')"
assert_eq "tls-verify-bypass passes" "pass" "$(printf '%s' "$out_clean" | jq -r '.checks[] | select(.name=="tls-verify-bypass") | .status')"
assert_eq "custom SSL_CERT_FILE clean passes" "pass" "$(printf '%s' "$out_clean" | jq -r '.checks[] | select(.name=="ca-env:SSL_CERT_FILE") | .status')"
assert_eq "system CA bundle clean passes" "pass" "$(printf '%s' "$out_clean" | jq -r '.checks[] | select(.name=="ca-bundle:system") | .status')"

# 2. TLS verification bypasses in env & dotfiles fail
echo "strict-ssl=false" > "$FAKE_HOME/.npmrc"
echo "insecure" > "$FAKE_HOME/.curlrc"
rc_bypass=0
out_bypass="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
    RIGZ_SYS_CERT_PEM="$CLEAN_PEM" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="" \
    NODE_TLS_REJECT_UNAUTHORIZED="0" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -t -j)" || rc_bypass=$?

assert_eq "TLS bypass returns non-zero exit code" "1" "$rc_bypass"
assert_eq "TLS bypass sets ok=false" "false" "$(printf '%s' "$out_bypass" | jq -r '.ok')"
bypass_detail="$(printf '%s' "$out_bypass" | jq -r '.checks[] | select(.name=="tls-verify-bypass") | .detail')"
assert_contains "detects NODE_TLS_REJECT_UNAUTHORIZED=0" "NODE_TLS_REJECT_UNAUTHORIZED=0" "$bypass_detail"
assert_contains "detects ~/.npmrc strict-ssl=false" ".npmrc:strict-ssl=false" "$bypass_detail"
assert_contains "detects ~/.curlrc insecure" ".curlrc:insecure" "$bypass_detail"
rm -f "$FAKE_HOME/.npmrc" "$FAKE_HOME/.curlrc"

# 3. Compromised eMudhra G3 root in custom CA bundle fails
rc_bad_ca=0
out_bad_ca="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
    RIGZ_SYS_CERT_PEM="$CLEAN_PEM" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="" \
    SSL_CERT_FILE="$BAD_PEM" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -t -j)" || rc_bad_ca=$?

assert_eq "compromised custom CA bundle returns exit code 1" "1" "$rc_bad_ca"
assert_eq "ca-env:SSL_CERT_FILE fails on eMudhra root" "fail" "$(printf '%s' "$out_bad_ca" | jq -r '.checks[] | select(.name=="ca-env:SSL_CERT_FILE") | .status')"

# 4. pip's vendored certifi copy: fails when it holds the eMudhra root, passes when PIP_CERT points at a clean bundle
FAKE_PY="$TMP_DIR/fake-python3"
# shellcheck disable=SC2016 # the fake interpreter expands FAKE_PIP_CERT at run time
printf '#!/usr/bin/env bash\nprintf "26.1.2|%s|%%s\\n" "${FAKE_PIP_CERT:-}"\n' "$BAD_PEM" > "$FAKE_PY"
chmod +x "$FAKE_PY"
rc_pip=0
out_pip="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
    RIGZ_SYS_CERT_PEM="$CLEAN_PEM" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="$FAKE_PY" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -t -j)" || rc_pip=$?
assert_eq "compromised pip vendored certifi returns exit code 1" "1" "$rc_pip"
assert_eq "ca-bundle:pip fails on eMudhra root" "fail" "$(printf '%s' "$out_pip" | jq -r --arg n "ca-bundle:pip:$FAKE_PY" '.checks[] | select(.name==$n) | .status')"
assert_contains "pip fix suggests upgrading pip" "pip>=26.2.2" "$(printf '%s' "$out_pip" | jq -r --arg n "ca-bundle:pip:$FAKE_PY" '.checks[] | select(.name==$n) | .fix')"

out_pip_cert="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" \
    RIGZ_SYS_CERT_PEM="$CLEAN_PEM" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="$FAKE_PY" FAKE_PIP_CERT="$CLEAN_PEM" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -t -j)"
assert_eq "ca-bundle:pip passes when PIP_CERT is clean" "pass" "$(printf '%s' "$out_pip_cert" | jq -r --arg n "ca-bundle:pip:$FAKE_PY" '.checks[] | select(.name==$n) | .status')"

echo "==> Running ca-trust library unit tests..."

# shellcheck source=modules/sec-distrust/lib/ca-trust.sh
source "$REPO_ROOT/modules/sec-distrust/lib/ca-trust.sh"
PINNED="$REPO_ROOT/modules/sec-distrust/data/emudhra.pem"
ECC_G3="86A1ECBA089C4A8D3BBE2734C612BA341D813E043CF9E8A862CD5C57A36BBE6B"

# 5. Pinned certificate file extracts and verifies every pin
mkdir -p "$TMP_DIR/pinned"
pinned_index="$(pinned_pem_extract "$PINNED" "$TMP_DIR/pinned")"
assert_eq "pinned file holds 18 verified certificates" "18" "$(wc -l <<<"$pinned_index" | tr -d ' ')"
assert_eq "first pinned certificate is emSign ECC Root CA - G3" "$ECC_G3" "$(head -1 <<<"$pinned_index" | cut -f2)"

awk '/^## / && !done { $2 = "0000000000000000000000000000000000000000000000000000000000000000"; done = 1 } { print }' "$PINNED" > "$TMP_DIR/tampered.pem"
mkdir -p "$TMP_DIR/tampered"
rc_pin=0
pinned_pem_extract "$TMP_DIR/tampered.pem" "$TMP_DIR/tampered" >/dev/null 2>&1 || rc_pin=$?
assert_eq "tampered pin is rejected" "1" "$rc_pin"

# 6. Bundle stripping removes only the matching root, keeps a backup, and is idempotent
BUNDLE="$TMP_DIR/bundle.pem"
{ echo "### header kept"; cat "$TMP_DIR/pinned/1.pem" "$TMP_DIR/pinned/2.pem"; } > "$BUNDLE"
assert_eq "pem_bundle_find locates the root" "1" "$(pem_bundle_find "$BUNDLE" "$ECC_G3")"
assert_eq "pem_bundle_strip reports counts" "2 1" "$(pem_bundle_strip "$BUNDLE" "$BUNDLE.orig" "$ECC_G3")"
assert_eq "stripped bundle no longer holds the root" "" "$(pem_bundle_find "$BUNDLE" "$ECC_G3")"
assert_eq "non-certificate lines are kept" "### header kept" "$(head -1 "$BUNDLE")"
assert_eq "backup keeps the original" "2" "$(grep -c 'BEGIN CERTIFICATE' "$BUNDLE.orig")"
rc_strip=0
pem_bundle_strip "$BUNDLE" "$BUNDLE.orig" "$ECC_G3" >/dev/null || rc_strip=$?
assert_eq "second strip is a no-op (exit 1)" "1" "$rc_strip"

# 7. distrust.sh rejects unknown options
rc_opt=0
bash "$REPO_ROOT/modules/sec-distrust/distrust.sh" --bogus >/dev/null 2>&1 || rc_opt=$?
assert_eq "distrust.sh unknown option exits 2" "2" "$rc_opt"

# 7b. distrust.sh runs as the user: it writes nothing itself and passes each write to rigz as one
#     command for root. The sudo here is a stand-in that records the command and runs nothing.
DT_BUNDLE="$TMP_DIR/distrust-bundle.pem"
{ echo "### header kept"; cat "$TMP_DIR/pinned/1.pem" "$TMP_DIR/pinned/2.pem"; } > "$DT_BUNDLE"
mkdir -p "$TMP_DIR/dt-bin"
cat > "$TMP_DIR/dt-bin/sudo" <<'DTSUDO'
#!/usr/bin/env bash
[[ -n "${SUDO_NEEDS_PASSWORD:-}" ]] && exit 1
echo "$*" >> "$DT_LOG"
exit 0
DTSUDO
chmod +x "$TMP_DIR/dt-bin/sudo"
run_distrust() {
    PATH="$TMP_DIR/dt-bin:$PATH" DT_LOG="$TMP_DIR/dt.log" RIGZ_BIN="$REPO_ROOT/tests/shell/rigz-step.sh" \
        RIGZ_SYS_CERT_PEM="$DT_BUNDLE" RIGZ_SKIP_LIVE_TLS=1 "$@" bash "$REPO_ROOT/modules/sec-distrust/distrust.sh" 2>&1 </dev/null
}
rc_dt=0
out_dt="$(run_distrust env)" || rc_dt=$?
dt_log="$(cat "$TMP_DIR/dt.log" 2>/dev/null || true)"
assert_eq "distrust.sh ends with 0 when root runs its writes" "0" "$rc_dt"
assert_contains "it says that rigz runs the writes as root" "rigz runs each write as root" "$out_dt"
assert_contains "the backup is one command for root" "-n -- cp -p $DT_BUNDLE $DT_BUNDLE.rigz-orig" "$dt_log"
assert_contains "the new bundle is copied beside the bundle by root" "$DT_BUNDLE.rigz-new" "$dt_log"
assert_contains "and moved into place by root" "-n -- mv $DT_BUNDLE.rigz-new $DT_BUNDLE" "$dt_log"
assert_eq "the script itself did not change the bundle" "2" "$(grep -c 'BEGIN CERTIFICATE' "$DT_BUNDLE")"
assert_eq "nor leave a file beside it" "" "$(find "$TMP_DIR" -name 'distrust-bundle.pem.*' | head -1)"
rm -f "$TMP_DIR/dt.log"
rc_dt=0
out_dt="$(run_distrust env SUDO_NEEDS_PASSWORD=1)" || rc_dt=$?
assert_eq "without the right to root it stops with exit 3" "3" "$rc_dt"
assert_eq "before any command for root" "" "$(cat "$TMP_DIR/dt.log" 2>/dev/null || true)"

# 7c. The configure hook of sec-distrust on Linux: what the check of sec-audit calls a fault,
#     setup ends. The sudo here runs the command, so the bundle of the test really changes.
# shellcheck source=lib/platform.sh
source "$REPO_ROOT/lib/platform.sh"
if platform_is_linux; then
    HK_BUNDLE="$TMP_DIR/hook-bundle.pem"
    { echo "### header kept"; cat "$TMP_DIR/pinned/1.pem" "$TMP_DIR/pinned/2.pem"; } > "$HK_BUNDLE"
    mkdir -p "$TMP_DIR/hk-bin"
    cat > "$TMP_DIR/hk-bin/sudo" <<'HKSUDO'
#!/usr/bin/env bash
[[ -n "${SUDO_NEEDS_PASSWORD:-}" ]] && exit 1
[[ "${1:-}" == -n ]] && shift
[[ "${1:-}" == -- ]] && shift
exec "$@"
HKSUDO
    chmod +x "$TMP_DIR/hk-bin/sudo"
    run_hook() {
        PATH="$TMP_DIR/hk-bin:$PATH" RIGZ_SYS_CERT_PEM="$HK_BUNDLE" "$@" \
            bash "$REPO_ROOT/tests/shell/run-hook.sh" configure sec-distrust 2>&1 </dev/null
    }
    out_hk="$(run_hook env SUDO_NEEDS_PASSWORD=1)" || true
    assert_contains "without the right to root the hook waits for a person" "needs-person: the system still trusts the compromised roots" "$out_hk"
    assert_eq "and leaves the bundle as it was" "2" "$(grep -c 'BEGIN CERTIFICATE' "$HK_BUNDLE")"
    out_hk="$(run_hook env)" || true
    assert_contains "with root the hook takes the root out" "changed: the compromised roots are out of the trust of the system" "$out_hk"
    assert_eq "the bundle no longer holds the root" "" "$(pem_bundle_find "$HK_BUNDLE" "$ECC_G3")"
    assert_eq "the original is kept beside it" "2" "$(grep -c 'BEGIN CERTIFICATE' "$HK_BUNDLE.rigz-orig")"
    out_hk="$(run_hook env SUDO_NEEDS_PASSWORD=1)" || true
    assert_contains "a second run changes nothing and needs no root" "ok: the compromised roots are not trusted" "$out_hk"
else
    printf "  ⏭ the configure hook of sec-distrust (skipped, needs Linux)\n"
fi

echo
# fleet classify_tier: a manifest at the top of a >64 KB file list must still match under pipefail
{ echo package.json; for i in $(seq 1 8000); do echo "src/deep/module_$i.ts"; done; } > "$TMP_DIR/big-files.txt"
tier_big="$(bash -c 'set -euo pipefail; source "$1"; classify_tier "$(cat "$2")" ""' _ "$REPO_ROOT/modules/sec-fleet/lib/fleet-analyze.sh" "$TMP_DIR/big-files.txt")"
assert_eq "fleet classify_tier finds package.json in a large file list" "service-or-pkg" "$tier_big"
tier_inline="$(bash -c 'set -euo pipefail; source "$1"; classify_tier "" "$2"' _ "$REPO_ROOT/modules/sec-fleet/lib/fleet-analyze.sh" "$(printf '.tool-versions:node 20\nMakefile:python3 x.py')")"
assert_eq "fleet classify_tier ignores .tool-versions refs when spotting inline scripts" "inline-script" "$tier_inline"

# The checks of VS Code run when its module is enabled, and only then: a machine without a desktop
# has no such module. A script that is run without rigz takes every module as enabled.
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"
if platform_is_macos; then
    code_settings="$FAKE_HOME/Library/Application Support/Code/User/settings.json"
else
    code_settings="$FAKE_HOME/.config/Code/User/settings.json"
fi
mkdir -p "$(dirname "$code_settings")"
echo '{"security.workspace.trust.enabled": false}' > "$code_settings"
out_code="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -s workstation -j 2>/dev/null || true)"
assert_eq "VS Code with Workspace Trust off fails the audit" "fail" "$(printf '%s' "$out_code" | jq -r '.checks[] | select(.name=="vscode-trust") | .status')"
out_code="$(HOME="$FAKE_HOME" XDG_CONFIG_HOME="$FAKE_HOME/.config" RIGZ_SKIP_LIVE_TLS=1 RIGZ_PIP_PYTHONS="" RIGZ_MODULES="core sec-audit" \
    bash "$REPO_ROOT/modules/sec-audit/audit.sh" -s workstation -j 2>/dev/null || true)"
assert_eq "without the VS Code module its checks are left out" "" "$(printf '%s' "$out_code" | jq -r '.checks[] | select(.name=="vscode-trust") | .status')"
assert_contains "the rest of the workstation audit still runs" '"workstation"' "$out_code"

if [[ "$failed" -gt 0 ]]; then
    printf "FAILED: %d failed, %d passed\n" "$failed" "$passed" >&2
    exit 1
fi
printf "PASSED: %d assertions\n" "$passed"
