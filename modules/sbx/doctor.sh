#!/usr/bin/env bash
# Check Docker Sandbox (sbx) host prerequisites, OCI buildx builder capability,
# sbx diagnose, global network policy, and credential bindings.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

ROOT="$RIGZ_ROOT"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"
# shellcheck source=lib/brew-trust.sh
source "$RIGZ_LIB/brew-trust.sh"
ensure_brew_in_path
SBX_VERIFIED_VERSION="${SBX_VERIFIED_VERSION:-v0.51.0}"
SBX_PREFIX="${SBX_PREFIX:-$HOME/.docker/sbx}"
SBX_SHIM="${SBX_SHIM:-$HOME/.local/bin/sbx}"

show_usage() {
    cat <<'EOF'
Usage: rigz sbx doctor [OPTIONS]

Check or install Docker Sandbox host prerequisites, OCI buildx capability, sbx diagnose, and network policy.

Options:
  -c, --check       Run all Docker Sandbox prerequisite checks (default action)
  -i, --install     Install the user-space sbx CLI and microVM runtime into ~/.docker/sbx and ~/.local/bin/sbx
  -u, --uninstall   Remove the user-space sbx installation (~/.docker/sbx and ~/.local/bin/sbx)
  -n, --dry-run     Print install/uninstall commands without executing
  -h, --help        Show this help message
EOF
}

do_check=0
do_install=0
do_uninstall=0
dry_run=0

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
        -u|--uninstall)
            do_uninstall=1
            shift
            ;;
        -n|--dry-run)
            dry_run=1
            shift
            ;;
        -h|--help)
            show_usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            show_usage >&2
            exit 2
            ;;
    esac
done

if [[ "$do_install" -eq 0 && "$do_uninstall" -eq 0 ]]; then
    do_check=1
fi

install_sbx() {
    if platform_is_macos; then
        local cask="docker/tap/sbx"
        if [[ "$dry_run" -eq 1 ]]; then
            echo "brew trust --cask $cask && brew install $cask"
            return 0
        fi
        echo "==> Installing Docker Sandboxes (sbx) via Homebrew..."
        # Homebrew 7 refuses a cask from an untrusted tap; trust only this one cask.
        brew_trust_cask "$cask" || true
        brew install "$cask"
        return 0
    fi

    local arch
    arch="$(platform_arch)" || { echo "  ❌  sbx has no release for this machine" >&2; return 1; }

    # The archive is pinned in data/downloads.json, with a sha256 for each architecture.
    if [[ "$dry_run" -eq 1 ]]; then
        printf 'rigz pkg fetch sbx -m sbx (%s) | tar -xz && PREFIX=%s ./docker-sbx/install.sh && ln -sf %s/bin/sbx %s\n' \
            "$arch" "$SBX_PREFIX" "$SBX_PREFIX" "$SBX_SHIM"
        return 0
    fi

    echo "==> Installing Docker Sandboxes (sbx) into $SBX_PREFIX (user-space, no sudo)..."
    local tmp_dir tarball
    if ! tarball="$(fetch_pinned sbx)"; then
        echo "  ❌  The sbx archive was not downloaded" >&2
        return 1
    fi
    tmp_dir="$(mktemp -d)"
    if ! tar -xzf "$tarball" -C "$tmp_dir"; then
        rm -rf "$tmp_dir"
        echo "  ❌  Failed to extract $tarball" >&2
        return 1
    fi

    PATH="$SBX_PREFIX/bin:$PATH" PREFIX="$SBX_PREFIX" "$tmp_dir/docker-sbx/install.sh"
    rm -rf "$tmp_dir"

    mkdir -p "$(dirname "$SBX_SHIM")"
    cat > "$SBX_SHIM" <<EOF
#!/usr/bin/env bash
export PATH="$SBX_PREFIX/bin:$SBX_PREFIX/libexec:\$PATH"
exec "$SBX_PREFIX/bin/sbx" "\$@"
EOF
    chmod +x "$SBX_SHIM"
    printf "  ✅  Installed sbx shim at %s (-> %s/bin/sbx)\n" "$SBX_SHIM" "$SBX_PREFIX"

    if [[ ! -e /dev/kvm ]]; then
        echo "  ⚠️  /dev/kvm not found: WSL2 microVMs require 'nestedVirtualization=true' under [wsl2] in %USERPROFILE%\\.wslconfig (then 'wsl --shutdown')."
    elif [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
        echo "  ⚠️  /dev/kvm is not usable by $USER: 'rigz sbx kvm -g' grants it until WSL restarts ('rigz sbx kvm' shows the permanent way)."
    fi

    if "$SBX_SHIM" policy ls --json >/dev/null 2>&1; then
        local policy_count
        policy_count="$("$SBX_SHIM" policy ls --json 2>/dev/null | jq -r '[.rules[]? | select(.resource_type=="network" and .applies_to=="all")] | length' 2>/dev/null || echo 0)"
        if [[ "${policy_count:-0}" -eq 0 ]]; then
            "$SBX_SHIM" policy init balanced >/dev/null 2>&1 && echo "  ✅  Initialized sbx global network policy (balanced)" || true
        fi
    fi

    if [[ -f "$ROOT/modules/ai-skills/skills.sh" ]]; then
        bash "$ROOT/modules/ai-skills/skills.sh" --install >/dev/null 2>&1 && echo "  ✅  Synced bundled skills into the sbx skill store" || true
    fi
}

uninstall_sbx() {
    if platform_is_macos; then
        if [[ "$dry_run" -eq 1 ]]; then
            echo "brew uninstall --cask docker/tap/sbx"
            return 0
        fi
        brew uninstall --cask docker/tap/sbx || true
        return 0
    fi

    if [[ "$dry_run" -eq 1 ]]; then
        printf 'rm -rf %s %s\n' "$SBX_PREFIX" "$SBX_SHIM"
        return 0
    fi

    echo "==> Removing user-space Docker Sandboxes (sbx) installation..."
    if [[ -x "$SBX_PREFIX/bin/sbx" ]]; then
        "$SBX_PREFIX/bin/sbx" daemon stop >/dev/null 2>&1 || true
    fi
    rm -rf "$SBX_PREFIX" "$SBX_SHIM"
    printf "  ✅  Removed %s and %s\n" "$SBX_PREFIX" "$SBX_SHIM"
}

if [[ "$do_uninstall" -eq 1 ]]; then
    uninstall_sbx
fi

if [[ "$do_install" -eq 1 ]]; then
    install_sbx
fi

if [[ "$do_check" -eq 0 ]]; then
    exit 0
fi

missing=0

check_bin() {
    local bin="$1"
    local hint="$2"
    if command -v "$bin" >/dev/null 2>&1; then
        printf "  ✅  %-14s %s\n" "$bin" "$(command -v "$bin")"
    else
        printf "  ❌  %-14s MISSING → %s\n" "$bin" "$hint"
        missing=1
    fi
}

echo "==> Checking host prerequisites for Docker Sandboxes (rigz sbx)..."
if platform_is_macos; then
    check_bin docker "brew install --cask docker (then start Docker Desktop)"
    check_bin sbx    "$(sbx_install_hint)"
    check_bin jq     "brew install jq"
    check_bin op     "brew install --cask 1password-cli"
else
    check_bin docker "rigz apps install -k docker (then start Docker Desktop)"
    check_bin sbx    "$(sbx_install_hint)"
    check_bin jq     "brew install jq"
    check_bin op     "rigz apps install -k 1password-cli (then run: rigz setup)"
fi

if [[ "$missing" -ne 0 ]]; then
    echo
    echo "❌ Install the missing tools above, then re-run 'rigz sbx doctor'."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    printf "  ❌  %-14s Docker daemon is not reachable (start Docker Desktop; on WSL2 also run: rigz tool docker -c)\n" "docker daemon"
    missing=1
else
    printf "  ✅  %-14s reachable\n" "docker daemon"

    probe_ctx="$(mktemp -d)"
    # No pipe: a docker that ends before it reads the file would make printf fail, and pipefail would
    # then report a builder that works as broken.
    if docker buildx build --output type=oci,dest=/dev/null -f - "$probe_ctx" <<<'FROM scratch' >/dev/null 2>&1; then
        # Capture first: awk exits at the first match, docker then fails on the closed pipe (exit 255
        # under a terminal), and pipefail with set -e ended the whole check here.
        builder_info="$(docker buildx inspect 2>/dev/null || true)"
        builder_name="$(awk -F': *' '/^Name:/{print $2; exit}' <<<"$builder_info")"
        printf "  ✅  %-14s builder '%s' can export OCI\n" "kit builder" "${builder_name:-default}"
    else
        printf "  ❌  %-14s active buildx builder cannot export OCI (run: rigz sbx kit-builder)\n" "kit builder"
        missing=1
    fi
    rm -rf "$probe_ctx"
fi

echo
echo "==> Running sbx diagnose..."
diag="$(sbx diagnose --json 2>/dev/null || true)"
if [[ -z "$diag" ]]; then
    printf "  ❌  %-14s could not run 'sbx diagnose --json'\n" "diagnose"
    missing=1
    diag='{}'
else
    # Authentication has its own section below. On Linux, Virtualization gets the hint that fits WSL2.
    kvm_hint=false
    platform_is_linux && kvm_hint=true
    not_pass="$(printf '%s' "$diag" | jq -r --argjson kvm "$kvm_hint" '.checks[] | select(.status!="pass" and .status!="skip" and .name!="Authentication") | "  \(if .status=="warn" then "⚠️ " else "❌ " end) \(.name): \(.message)\(if $kvm and .name=="Virtualization" then "\n      → rigz sbx kvm (shows who can use /dev/kvm; -g grants it until WSL restarts)" elif (.hint//"")=="" then "" else "\n      → " + .hint end)"' 2>/dev/null || true)"
    if [[ -z "$not_pass" ]]; then
        printf "  ✅  %-14s all sbx checks pass\n" "diagnose"
    else
        printf "%s\n" "$not_pass"
        if ! printf '%s' "$diag" | jq -e '[.checks[] | select(.status!="pass" and .status!="warn" and .status!="skip" and .name!="Authentication")] | length == 0' >/dev/null 2>&1; then
            missing=1
        fi
    fi
fi

# sbx refuses to create or list a sandbox, and to read its policy, until it is signed in to Docker.
# Without this check the first sign of that is a failed `sbx create`, or a policy reported as missing.
echo
echo "==> Checking the Docker sign-in of sbx..."
signed_in=unknown
auth_status="$(printf '%s' "$diag" | jq -r '.checks[]? | select(.name=="Authentication") | .status' 2>/dev/null || true)"
case "$auth_status" in
    pass) signed_in=yes ;;
    fail|warn|error) signed_in=no ;;
    *)
        # diagnose skips the check when the daemon is down: ask a command that needs the sign-in.
        probe="$(sbx ls 2>&1 || true)"
        if grep -qi "not signed in" <<<"$probe"; then
            signed_in=no
        elif sbx ls >/dev/null 2>&1; then
            signed_in=yes
        fi
        ;;
esac
case "$signed_in" in
    yes) printf "  ✅  %-14s signed in to Docker\n" "sbx login" ;;
    no)
        printf "  ❌  %-14s not signed in to Docker → run in your own terminal: sbx login\n" "sbx login"
        echo "      It asks you to confirm a code in the browser, which an agent's shell cannot do."
        missing=1
        ;;
    *) printf "  ⚠️  %-14s could not tell whether sbx is signed in (try: sbx ls)\n" "sbx login" ;;
esac

echo
echo "==> Checking global sbx network policy & version..."
policy_count="$(sbx policy ls --json 2>/dev/null | jq -r '[.rules[]? | select(.resource_type=="network" and .applies_to=="all")] | length' 2>/dev/null || echo 0)"
if [[ "$signed_in" == no ]]; then
    printf "  ℹ️  %-14s not checked: sbx shows its policy only after the sign-in\n" "policy"
elif [[ "${policy_count:-0}" -gt 0 ]]; then
    printf "  ✅  %-14s global network policy initialized\n" "policy"
else
    printf "  ❌  %-14s MISSING → run: sbx policy init balanced\n" "policy"
    missing=1
fi

installed_ver="$(sbx version --json 2>/dev/null | jq -r '.client.version // empty' 2>/dev/null || true)"
if [[ -z "$installed_ver" ]]; then
    installed_ver="$(sbx version 2>/dev/null | awk '{print $3; exit}' || true)"
fi
if [[ -n "$installed_ver" ]]; then
    if [[ "$installed_ver" == "$SBX_VERIFIED_VERSION" ]]; then
        printf "  ✅  %-14s %s (matches verified version)\n" "sbx version" "$installed_ver"
    else
        printf "  ℹ️  %-14s installed %s (verified against %s)\n" "sbx version" "$installed_ver" "$SBX_VERIFIED_VERSION"
    fi
fi

# The module that claims sbx.kit reports what its kit needs.
# shellcheck source=modules/sbx/lib/kit.sh
source "$RIGZ_ROOT/modules/sbx/lib/kit.sh"
if sbx_kit_has sbx_kit_check; then
    echo
    echo "==> Checking the sandbox kit in use ($(sbx_kit_path))..."
    sbx_kit_check
fi

echo
echo "==> Checking sbx shared skill store (linked into the ai-sandbox kit)..."
store_skills="$(sbx skills ls --json 2>/dev/null | jq -r '.skills[]?' 2>/dev/null || true)"
missing_skills=()
for dir in "$ROOT"/skills/*/; do
    skill="$(basename "$dir")"
    # Optional skills (metadata.scope: optional) belong in the store only once installed on the host
    if grep -qE '^[[:space:]]+scope:[[:space:]]*optional[[:space:]]*$' "$dir/SKILL.md" 2>/dev/null \
        && [[ ! -f "$HOME/.agents/skills/$skill/SKILL.md" ]]; then
        continue
    fi
    grep -qx "$skill" <<<"$store_skills" || missing_skills+=("$skill")
done
if [[ "${#missing_skills[@]}" -eq 0 ]]; then
    printf "  ✅  %-14s all bundled skills in the sbx store\n" "skills"
else
    printf "  ⚠️  %-14s missing from sbx store: %s (run: rigz ai skills -i)\n" "skills" "${missing_skills[*]}"
fi

echo
if [[ "$missing" -ne 0 ]]; then
    echo "❌ Fix the items marked above, then re-run 'rigz sbx doctor'."
    exit 1
fi
echo "All Docker Sandbox checks passed."
