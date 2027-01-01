#!/usr/bin/env bash
# Install, check, test, or remove optional MCP server bundles (an MCP server plus its skill) for
# Claude Code, Codex, Antigravity, and Copilot. Bundles are declared in modules/ai-mcp/data/mcp.json.
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"
# shellcheck source=lib/platform.sh
source "$RIGZ_LIB/platform.sh"

ROOT="$RIGZ_ROOT"
# shellcheck source=lib/lists.sh
source "$RIGZ_LIB/lists.sh"
# shellcheck source=lib/common.sh
source "$RIGZ_LIB/common.sh"
# MANIFEST_OWN is the file of this module: an upgrade of the pins (-U) reads and writes it, and
# never the copy with the bundles of an overlay.
MANIFEST_OWN="${RIGZ_MCP_MANIFEST:-$ROOT/modules/ai-mcp/data/mcp.json}"
MANIFEST="${RIGZ_MCP_MANIFEST:-$(rigz_list "$ROOT/modules/ai-mcp/data/mcp.json")}"

show_usage() {
    cat <<'EOF'
Usage: rigz ai mcp [OPTIONS] [bundle]

Optional MCP server bundles from modules/ai-mcp/data/mcp.json. Each bundle pins an npm MCP server, registers it
globally for the installed agents (Claude Code, Codex, Antigravity, Copilot) through a pinned
add-mcp, fetches its assets, and installs its skill. Nothing is installed by rigz setup.

Options:
  -l, --list         List bundles and where each is registered (default)
  -i, --install      Install a bundle: verify pins, fetch assets, register the server, install the skill
  -m, --mode <mode>  With -i: host (the server runs on this machine, the default) or container (it runs in
                     a hardened container behind an egress firewall; needs Docker). Without -m, an
                     installed bundle keeps its mode
  -c, --check        Check registered pins, assets, and the skill (a bundle that is not installed is skipped)
  -t, --test         Live test: start the server and browse https://example.com (headless)
  -u, --uninstall    Remove the server from every agent config and remove the skill
  -p, --prune        Uninstall the bundles that left the list (of rigz or of an overlay) and are still
                     installed, after a question; -y asks nothing, -P also deletes their assets
  -P, --purge        With -u, also delete the downloaded assets (e.g. the camoufox browser cache)
  -s, --sync         Re-apply modules/ai-mcp/data/mcp.json to installed bundles whose registration or assets drifted
  -U, --update-pins  Bump pins in modules/ai-mcp/data/mcp.json to the latest npm release, and the container image digest to
                     that release, and print a review of the change
  -n, --dry-run      With -U, only report newer releases; change nothing
  -y, --yes          Do not ask before a large download
  -h, --help         Show this help message

Container mode keeps the browser away from this machine's files and network: the image is pinned
by digest in modules/ai-mcp/data/mcp.json, and the bundle's skill ships the script that starts it. Use it for
any address you do not trust.
The firewall is built from the skill's files, so -s prepares the images again when the skill has a
newer version, and removes the images it replaced.
-U moves the image pin with the bundle's version: it reads the digest of the tag for that version
from the registry, and pulls nothing. A tag that gives another digest for the same version is
reported and left alone.
container.platform in modules/ai-mcp/data/mcp.json names the platform of an image with one build, so a machine
of another architecture (an Apple Silicon Mac) pulls that build and runs it emulated. -U refuses a
release that has no build for it.

Bundles are opt-in. After -i, -u or -s, restart running agents so they reload their MCP config.
Upgrading is two steps: -U edits the tracked modules/ai-mcp/data/mcp.json (review and commit it), then -s applies
it. rigz update ai-mcp runs -U -n (report only) and -s, so it never installs an unreviewed release.
EOF
}

die() { echo "❌ $*" >&2; exit 1; }

need() {
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" &>/dev/null || die "'$cmd' is required (run: rigz tool node -i -l for node/npm/npx, rigz setup for jq)"
    done
}

bundle_field() { jq -r --arg b "$1" ".bundles[\$b].$2 // empty" "$MANIFEST"; }

bundle_names() { jq -r '.bundles | keys[]' "$MANIFEST"; }

pin_of() { printf '%s@%s' "$(bundle_field "$1" package)" "$(bundle_field "$1" version)"; }

# Agent CLIs (by binary name) mapped to add-mcp agent ids.
agent_bins() { jq -r '.agents | keys[]' "$MANIFEST"; }
agent_id() { jq -r --arg a "$1" '.agents[$a]' "$MANIFEST"; }

copilot_cfg() { printf '%s/mcp-config.json' "${COPILOT_HOME:-$HOME/.copilot}"; }

# registered_args <agent-bin> <server> prints the server's args as one line, or nothing.
registered_args() {
    local agent="$1" server="$2" file
    case "$agent" in
        claude) file="$HOME/.claude.json" ;;
        copilot) file="$(copilot_cfg)" ;;
        agy) file="$HOME/.gemini/config/mcp_config.json" ;;
        codex)
            file="$HOME/.codex/config.toml"
            [[ -f "$file" ]] || return 0
            awk -v s="[mcp_servers.$server]" '
                $0 == s { f = 1; next }
                /^[[:space:]]*\[/ { f = 0 }
                # A long argument makes the writer wrap the array over several lines: join them.
                f && collecting { sub(/^[[:space:]]+/, ""); out = out " " $0; if (index($0, "]")) { print out; exit } next }
                f && /^[[:space:]]*args[[:space:]]*=/ {
                    sub(/^[^=]*=[[:space:]]*/, ""); out = $0
                    if (index($0, "]")) { print out; exit }
                    collecting = 1
                }
            ' "$file"
            return 0
            ;;
        *) return 0 ;;
    esac
    [[ -f "$file" ]] || return 0
    jq -r --arg s "$server" '.mcpServers[$s].args // empty | join(" ")' "$file" 2>/dev/null || true
}

# registered_env <agent-bin> <server> <KEY> prints one environment value of the server entry, or nothing.
registered_env() {
    local agent="$1" server="$2" key="$3" file
    case "$agent" in
        claude) file="$HOME/.claude.json" ;;
        copilot) file="$(copilot_cfg)" ;;
        agy) file="$HOME/.gemini/config/mcp_config.json" ;;
        codex)
            file="$HOME/.codex/config.toml"
            [[ -f "$file" ]] || return 0
            awk -v s="[mcp_servers.$server.env]" -v k="$key" '
                { line = $0; sub(/^[[:space:]]+/, "", line) }
                line == s { f = 1; next }
                line ~ /^\[/ { f = 0 }
                f && index(line, k) == 1 { sub(/^[^=]*=[[:space:]]*/, "", line); gsub(/^"|"$/, "", line); print line; exit }
            ' "$file"
            return 0
            ;;
        *) return 0 ;;
    esac
    [[ -f "$file" ]] || return 0
    jq -r --arg s "$server" --arg k "$key" '.mcpServers[$s].env[$k] // empty' "$file" 2>/dev/null || true
}

# Container mode: the bundle's skill ships the script that starts the server in a hardened
# container behind an egress firewall; modules/ai-mcp/data/mcp.json pins the image by digest.
runner_of() { printf '%s/.agents/skills/%s/%s' "$HOME" "$(bundle_field "$1" skill)" "$(bundle_field "$1" container.runner)"; }
image_of() { bundle_field "$1" container.image; }
IMAGE_ENV="CAMOUFOX_SANDBOX_IMAGE"
# container.platform names the platform of the image, for an image with one build. The runner knows
# the platform of its own pinned image only: once -U moves the pin, it would let the runtime choose,
# and a machine of another architecture (an Apple Silicon Mac) would find no build to pull.
platform_of() { bundle_field "$1" container.platform; }
PLATFORM_ENV="CAMOUFOX_SANDBOX_PLATFORM"

# container_env_of <bundle> prints the runner's environment, one KEY=value per line.
container_env_of() {
    local p
    printf '%s=%s\n' "$IMAGE_ENV" "$(image_of "$1")"
    p="$(platform_of "$1")"
    [[ -z "$p" ]] || printf '%s=%s\n' "$PLATFORM_ENV" "$p"
}
# The registration also records which version of the skill the images were prepared with. The
# firewall image is built from the skill's own files, so a newer skill must rebuild it; without
# this record a changed firewall would keep running in its old form.
SKILL_ENV="RIGZ_MCP_SKILL_VERSION"

# skill_version_of <bundle> prints metadata.version of the bundle's installed skill, or nothing.
skill_version_of() {
    local f
    f="$HOME/.agents/skills/$(bundle_field "$1" skill)/SKILL.md"
    [[ -f "$f" ]] || return 0
    awk '/^[[:space:]]+version:/ { gsub(/["\047]/, "", $2); print $2; exit }' "$f"
}

# container_drift <bundle> <agent-bin> prints why a container registration no longer matches, or nothing.
container_drift() {
    local b="$1" a="$2" server args got want
    server="$(bundle_field "$b" server)"
    args="$(registered_args "$a" "$server")"
    if [[ "$args" != *"$(runner_of "$b")"* ]]; then echo "it does not start the skill's runner"; return 0; fi
    got="$(registered_env "$a" "$server" "$IMAGE_ENV")"
    if [[ "$got" != "$(image_of "$b")" ]]; then echo "it names another image than modules/ai-mcp/data/mcp.json"; return 0; fi
    got="$(registered_env "$a" "$server" "$PLATFORM_ENV")"
    want="$(platform_of "$b")"
    if [[ "$got" != "$want" ]]; then
        echo "it names ${got:-no platform}, and modules/ai-mcp/data/mcp.json names ${want:-none}"
        return 0
    fi
    got="$(registered_env "$a" "$server" "$SKILL_ENV")"
    want="$(skill_version_of "$b")"
    if [[ "$got" != "$want" ]]; then
        echo "the skill is now ${want:-missing}, and the images were prepared with ${got:-an unknown version}"
    fi
    return 0
}

# bundle_mode <bundle> prints host or container from the first registered agent, or nothing.
bundle_mode() {
    local b="$1" a args runner
    runner="$(bundle_field "$b" container.runner)"
    for a in "${agents_all[@]}"; do
        args="$(registered_args "$a" "$(bundle_field "$b" server)")"
        [[ -n "$args" ]] || continue
        if [[ -n "$runner" && "$args" == *"$runner"* ]]; then echo container; else echo host; fi
        return 0
    done
    return 0
}

# registration_ok <bundle> <agent-bin> <mode> succeeds when the agent's entry matches the manifest.
registration_ok() {
    local b="$1" a="$2" m="$3" args server
    server="$(bundle_field "$b" server)"
    args="$(registered_args "$a" "$server")"
    if [[ "$m" == container ]]; then
        [[ -n "$args" && -z "$(container_drift "$b" "$a")" ]]
    else
        [[ "$args" == *"$(pin_of "$b")"* ]]
    fi
}

# assets.cacheDir holds one folder per system, relative to the home folder: each system keeps
# caches in its own place.
cache_dir_of() { bundle_field "$1" "assets.cacheDir.$(platform_os)"; }
browser_cache() { printf '%s/%s' "$HOME" "$(cache_dir_of "$1")"; }

# installed_browser prints "<version>-<release>" from the asset cache, or nothing.
installed_browser() {
    local f
    f="$(browser_cache "$1")/version.json"
    [[ -f "$f" ]] || return 0
    jq -r '"\(.version)-\(.release)"' "$f" 2>/dev/null || true
}

# verify_integrity <package@version> <expected sha512> compares the registry's published integrity
# with the pin in modules/ai-mcp/data/mcp.json, so a changed tarball or a wrong pin stops the install.
verify_integrity() {
    local spec="$1" want="$2" got
    got="$(npm view "$spec" dist.integrity 2>/dev/null || true)"
    if [[ -z "$got" ]]; then
        die "Could not read the integrity of $spec from the npm registry"
    fi
    [[ "$got" == "$want" ]] || die "Integrity mismatch for $spec: registry has $got, modules/ai-mcp/data/mcp.json pins $want"
    echo "  ✅  $spec integrity matches the pin"
}

add_mcp_spec() { printf '%s@%s' "$(jq -r '.addMcp.package' "$MANIFEST")" "$(jq -r '.addMcp.version' "$MANIFEST")"; }

installed_agents() {
    local a
    while IFS= read -r a; do
        command -v "$a" &>/dev/null && printf '%s\n' "$a"
    done < <(agent_bins)
    return 0
}

is_installed() {
    local b="$1" a
    while IFS= read -r a; do
        [[ -n "$(registered_args "$a" "$(bundle_field "$b" server)")" ]] && return 0
    done < <(agent_bins)
    [[ -f "$HOME/.agents/skills/$(bundle_field "$b" skill)/SKILL.md" ]]
}

do_list() {
    local b a args pin row m
    echo "==> Optional MCP bundles (modules/ai-mcp/data/mcp.json):"
    printf "  %-12s %-28s %-9s %-9s %-9s %-9s %-10s %-7s %s\n" "BUNDLE" "PIN" "claude" "codex" "copilot" "agy" "assets" "skill" "mode"
    while IFS= read -r b; do
        pin="$(pin_of "$b")"
        m="$(bundle_mode "$b")"
        row=()
        for a in claude codex copilot agy; do
            args="$(registered_args "$a" "$(bundle_field "$b" server)")"
            if [[ -z "$args" ]]; then row+=("-")
            elif registration_ok "$b" "$a" "${m:-host}"; then row+=("ok")
            else row+=("drift")
            fi
        done
        # In container mode the assets are the pinned image; on the host, the browser download.
        if [[ "$m" == container ]]; then
            if docker image inspect "$(image_of "$b")" >/dev/null 2>&1; then row+=("ok"); else row+=("-"); fi
        elif [[ "$(installed_browser "$b")" == "$(bundle_field "$b" assets.browser)" ]]; then row+=("ok"); else row+=("-"); fi
        if [[ -f "$HOME/.agents/skills/$(bundle_field "$b" skill)/SKILL.md" ]]; then row+=("ok"); else row+=("-"); fi
        printf "  %-12s %-28s %-9s %-9s %-9s %-9s %-10s %-7s %s\n" "$b" "$pin" "${row[@]}" "${m:--}"
    done < <(bundle_names)
}

confirm_download() {
    local b="$1" size
    size="$(bundle_field "$b" assets.size)"
    [[ "$assume_yes" -eq 1 ]] && return 0
    [[ "$(installed_browser "$b")" == "$(bundle_field "$b" assets.browser)" ]] && return 0
    if [[ ! -t 0 ]]; then
        die "$b downloads about $size into ~/$(cache_dir_of "$b"); re-run with -y to confirm"
    fi
    local reply
    read -r -p "  $b downloads about $size into ~/$(cache_dir_of "$b"). Continue? [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]] || die "Cancelled"
}

# do_install_container registers the bundle's server as "bash <skill>/<runner> run": a pinned image,
# no host path, no capability, a read-only system, and an egress firewall in front. The runner
# belongs to the bundle's skill, so the skill is installed first.
do_install_container() {
    local b="$1" server image runner size a agents=() failed=0 reply
    server="$(bundle_field "$b" server)"
    image="$(image_of "$b")"
    [[ -n "$image" ]] || die "$b has no container mode (no container.image in modules/ai-mcp/data/mcp.json)"
    command -v docker &>/dev/null || die "Container mode needs Docker (run: rigz apps install -k docker, then start Docker Desktop)"
    need node npm npx jq
    docker info >/dev/null 2>&1 || die "Docker is not reachable (start Docker Desktop; on WSL2 also run: rigz tool docker -c)"
    echo "==> Installing MCP bundle $b in container mode (${image##*@})..."

    size="$(bundle_field "$b" container.size)"
    if [[ "$assume_yes" -ne 1 ]] && ! docker image inspect "$image" >/dev/null 2>&1; then
        if [[ ! -t 0 ]]; then
            die "$b pulls an image of about $size; re-run with -y to confirm"
        fi
        read -r -p "  $b pulls an image of about $size. Continue? [y/N] " reply
        [[ "$reply" =~ ^[Yy]$ ]] || die "Cancelled"
    fi

    verify_integrity "$(add_mcp_spec)" "$(jq -r '.addMcp.integrity' "$MANIFEST")"

    bash "$ROOT/modules/ai-skills/skills.sh" -i -s "$(bundle_field "$b" skill)"
    runner="$(runner_of "$b")"
    [[ -f "$runner" ]] || die "The skill $(bundle_field "$b" skill) did not bring $runner"

    # What this machine ran before, to remove it once the new registration is in place.
    local old_image="" old_fw="" fw_name skill_ver
    fw_name="$(bundle_field "$b" container.firewallImage)"
    skill_ver="$(skill_version_of "$b")"
    for a in "${agents_all[@]}"; do
        old_image="$(registered_env "$a" "$server" "$IMAGE_ENV")"
        [[ -n "$old_image" ]] && break
    done
    [[ -n "$fw_name" ]] && old_fw="$(docker images -q "$fw_name" 2>/dev/null | head -n 1 || true)"

    echo "  ==> Pulling the pinned image and building the firewall image..."
    local cenv=() e
    mapfile -t cenv < <(container_env_of "$b")
    env "${cenv[@]}" bash "$runner" pull || die "Could not prepare the sandbox images"
    echo "  ==> Checking that the sandbox holds on this machine..."
    env "${cenv[@]}" bash "$runner" check \
        || die "The sandbox check failed, so nothing was registered. The output above says which rule does not hold."

    mapfile -t agents < <(installed_agents)
    [[ ${#agents[@]} -gt 0 ]] || die "No supported agent CLI found (claude, codex, copilot, agy; run: rigz setup)"
    # Changing the mode replaces the entry: remove the old one first, so no half of it survives.
    if [[ "$(bundle_mode "$b")" == host ]]; then
        remove_server "$server" >/dev/null || die "Could not remove the host-mode registration of $server"
    fi
    local add_args=("bash $runner run" -g -y -n "$server" --env "$SKILL_ENV=$skill_ver")
    for e in "${cenv[@]}"; do add_args+=(--env "$e"); done
    for a in "${agents[@]}"; do add_args+=(-a "$(agent_id "$a")"); done
    echo "  ==> Registering $server (container) for: ${agents[*]}"
    npx -y "$(add_mcp_spec)" "${add_args[@]}" </dev/null >/dev/null

    for a in "${agents[@]}"; do
        if registration_ok "$b" "$a" container; then
            printf "  ✅  %-8s %s registered to run in the container\n" "$a" "$server"
        else
            printf "  ❌  %-8s %s is not registered for the container\n" "$a" "$server" >&2
            failed=1
        fi
    done
    [[ "$failed" -eq 0 ]] || die "Registration incomplete for $b"

    # Only now, with the new registration checked, drop what it replaced. An image that a running
    # container still uses is refused by docker and stays; the next sync tries again.
    local new_fw=""
    if [[ -n "$old_image" && "$old_image" != "$image" && "${old_image%@*}" == "${image%@*}" ]] \
        && docker image inspect "$old_image" >/dev/null 2>&1; then
        if docker rmi "$old_image" >/dev/null 2>&1; then
            echo "  🗑️   Removed the previous image ${old_image##*@}"
        else
            echo "  ℹ️   The previous image ${old_image##*@} is still in use and was kept"
        fi
    fi
    [[ -n "$fw_name" ]] && new_fw="$(docker images -q "$fw_name" 2>/dev/null | head -n 1 || true)"
    # Some image stores drop an image as soon as its tag moves to a new build: then nothing is left to remove.
    if [[ -n "$old_fw" && -n "$new_fw" && "$old_fw" != "$new_fw" ]] && docker image inspect "$old_fw" >/dev/null 2>&1; then
        if docker rmi "$old_fw" >/dev/null 2>&1; then
            echo "  🗑️   Removed the previous firewall image $old_fw"
        else
            echo "  ℹ️   The previous firewall image $old_fw is still in use and was kept"
        fi
    fi
    echo "  ℹ️   Restart running agents to load $server. Live test: rigz ai mcp -t $b"
    echo "  ℹ️   In the container the virtual display works: calls need no headless argument."
}

do_install() {
    local b="$1" pin server fetch want got a agents=() env_args=() k v m
    m="${mode:-$(bundle_mode "$b")}"
    if [[ "${m:-host}" == container ]]; then
        do_install_container "$b"
        return 0
    fi
    need node npm npx jq
    pin="$(pin_of "$b")"
    server="$(bundle_field "$b" server)"
    echo "==> Installing MCP bundle $b ($pin)..."
    confirm_download "$b"

    verify_integrity "$(add_mcp_spec)" "$(jq -r '.addMcp.integrity' "$MANIFEST")"
    verify_integrity "$pin" "$(bundle_field "$b" integrity)"

    # Fetch the browser assets explicitly: npm runs with --ignore-scripts here, and the server itself
    # runs with PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 so it never starts a large download mid-session.
    fetch="$(bundle_field "$b" assets.fetch)"
    want="$(bundle_field "$b" assets.browser)"
    if [[ -n "$fetch" ]]; then
        if [[ "$(installed_browser "$b")" == "$want" ]]; then
            echo "  ✅  Browser $want already in ~/$(cache_dir_of "$b")"
        else
            echo "  ==> Fetching browser assets with $fetch (pinned and SHA-256 checked by the package)..."
            env -u PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD npx -y -p "$pin" "$fetch"
            got="$(installed_browser "$b")"
            [[ "$got" == "$want" ]] || die "Browser fetch did not leave version $want in ~/$(cache_dir_of "$b") (found: ${got:-none})"
            echo "  ✅  Browser $got installed"
        fi
    fi

    mapfile -t agents < <(installed_agents)
    [[ ${#agents[@]} -gt 0 ]] || die "No supported agent CLI found (claude, codex, copilot, agy; run: rigz setup)"
    if [[ "$(bundle_mode "$b")" == container ]]; then
        remove_server "$server" >/dev/null || die "Could not remove the container-mode registration of $server"
    fi
    local add_args=("$pin" -g -y -n "$server")
    for a in "${agents[@]}"; do add_args+=(-a "$(agent_id "$a")"); done
    while IFS=$'\t' read -r k v; do
        [[ -n "$k" ]] && env_args+=(--env "$k=$v")
    done < <(jq -r --arg b "$b" '.bundles[$b].env // {} | to_entries[] | "\(.key)\t\(.value)"' "$MANIFEST")
    echo "  ==> Registering $server for: ${agents[*]}"
    npx -y "$(add_mcp_spec)" "${add_args[@]}" "${env_args[@]}" </dev/null >/dev/null

    local failed=0
    for a in "${agents[@]}"; do
        if [[ "$(registered_args "$a" "$server")" == *"$pin"* ]]; then
            printf "  ✅  %-8s %s registered with %s\n" "$a" "$server" "$pin"
        else
            printf "  ❌  %-8s %s is not registered with %s\n" "$a" "$server" "$pin" >&2
            failed=1
        fi
    done
    [[ "$failed" -eq 0 ]] || die "Registration incomplete for $b"

    bash "$ROOT/modules/ai-skills/skills.sh" -i -s "$(bundle_field "$b" skill)"
    echo "  ℹ️   Restart running agents to load $server. Live test: rigz ai mcp -t $b"
}

do_check() {
    local b="$1" pin server a args warnings=0 got want
    pin="$(pin_of "$b")"
    server="$(bundle_field "$b" server)"
    if ! is_installed "$b"; then
        printf "  ℹ️   %-12s optional, not installed (run: rigz ai mcp -i %s)\n" "$b" "$b"
        return 0
    fi
    local m image
    m="$(bundle_mode "$b")"
    m="${m:-host}"
    image="$(image_of "$b")"
    if [[ "$m" == container ]]; then
        echo "==> Checking MCP bundle $b (container, ${image##*@})..."
    else
        echo "==> Checking MCP bundle $b ($pin)..."
    fi
    for a in "${agents_all[@]}"; do
        command -v "$a" &>/dev/null || continue
        args="$(registered_args "$a" "$server")"
        if [[ -z "$args" ]]; then
            printf "  ⚠️  %-8s %s not registered (run: rigz ai mcp -i %s)\n" "$a" "$server" "$b"; warnings=$((warnings + 1))
        elif [[ "$m" == container ]] && ! registration_ok "$b" "$a" "$m"; then
            printf "  ⚠️  %-8s %s drifted: %s (run: rigz ai mcp -s %s)\n" "$a" "$server" "$(container_drift "$b" "$a")" "$b"; warnings=$((warnings + 1))
        elif ! registration_ok "$b" "$a" "$m"; then
            printf "  ⚠️  %-8s %s drifted from the pin: %s (run: rigz ai mcp -i %s)\n" "$a" "$server" "$args" "$b"; warnings=$((warnings + 1))
        elif [[ "$m" == container ]]; then
            printf "  ✅  %-8s %s runs in the container, image pinned by digest\n" "$a" "$server"
        else
            printf "  ✅  %-8s %s pinned to %s\n" "$a" "$server" "$pin"
        fi
    done
    if [[ "$m" == container ]]; then
        if docker image inspect "$image" >/dev/null 2>&1; then
            echo "  ✅  Image ${image##*@} is on this machine"
        else
            echo "  ⚠️  The pinned image is not on this machine (run: rigz ai mcp -i $b)"; warnings=$((warnings + 1))
        fi
        if [[ -f "$(runner_of "$b")" ]]; then
            echo "  ✅  Runner $(bundle_field "$b" container.runner) from the skill"
        else
            echo "  ⚠️  The runner $(runner_of "$b") is missing (run: rigz ai mcp -i $b)"; warnings=$((warnings + 1))
        fi
    fi
    want="$(bundle_field "$b" assets.browser)"
    if [[ "$m" != container && -n "$want" ]]; then
        got="$(installed_browser "$b")"
        if [[ "$got" == "$want" ]]; then
            echo "  ✅  Browser $got in ~/$(cache_dir_of "$b")"
        else
            echo "  ⚠️  Browser ${got:-missing}, expected $want (run: rigz ai mcp -i $b)"; warnings=$((warnings + 1))
        fi
    fi
    if [[ -f "$HOME/.agents/skills/$(bundle_field "$b" skill)/SKILL.md" ]]; then
        echo "  ✅  Skill $(bundle_field "$b" skill) in ~/.agents/skills"
    else
        echo "  ⚠️  Skill $(bundle_field "$b" skill) missing (run: rigz ai mcp -i $b)"; warnings=$((warnings + 1))
    fi
    [[ "$warnings" -eq 0 ]]
}

# do_test speaks MCP JSON-RPC over stdio to a fresh server and browses https://example.com headless.
do_test() {
    local b="$1" pin line result="" deadline k v
    need npx jq
    pin="$(pin_of "$b")"
    local env_set=() cmd=()
    if [[ "$(bundle_mode "$b")" == container ]]; then
        need docker
        echo "==> Live test of $b (container): browse https://example.com..."
        mapfile -t env_set < <(container_env_of "$b")
        cmd=(bash "$(runner_of "$b")" run)
    else
        echo "==> Live test of $b ($pin): browse https://example.com headless..."
        while IFS=$'\t' read -r k v; do
            [[ -n "$k" ]] && env_set+=("$k=$v")
        done < <(jq -r --arg b "$b" '.bundles[$b].env // {} | to_entries[] | "\(.key)\t\(.value)"' "$MANIFEST")
        cmd=(npx -y "$pin")
    fi
    coproc SRV { env "${env_set[@]}" "${cmd[@]}" 2>/dev/null; }
    # shellcheck disable=SC2153 # SRV_PID is set by coproc SRV
    local srv_out srv_in srv_pid="$SRV_PID"
    exec {srv_out}<&"${SRV[0]}" {srv_in}>&"${SRV[1]}"
    printf '%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"rigz","version":"1"}}}' \
        '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
        '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"browse","arguments":{"url":"https://example.com","headless":true,"waitStrategy":"domcontentloaded","outputMode":"metadata"}}}' \
        >&"$srv_in"
    deadline=$((SECONDS + ${RIGZ_MCP_TEST_TIMEOUT:-120}))
    while (( SECONDS < deadline )); do
        if IFS= read -r -t 5 line <&"$srv_out"; then
            if [[ "$(jq -r '.id // empty' <<<"$line" 2>/dev/null)" == 2 ]]; then result="$line"; break; fi
        elif ! kill -0 "$srv_pid" 2>/dev/null; then
            break
        fi
    done
    exec {srv_in}>&- {srv_out}<&-
    kill "$srv_pid" 2>/dev/null || true
    wait "$srv_pid" 2>/dev/null || true
    if [[ -z "$result" ]]; then
        die "No answer from the server within ${RIGZ_MCP_TEST_TIMEOUT:-120}s"
    fi
    if [[ "$(jq -r '.result.isError // false' <<<"$result")" == true ]]; then
        die "Browse failed: $(jq -r '.result.content[0].text // .' <<<"$result")"
    fi
    echo "  ✅  $(jq -r '.result.structuredContent | "\(.url) \(.status) \(.title)"' <<<"$result")"
}

# remove_server deletes one server entry from every agent config, through the agent's own CLI where
# it has one (add-mcp remove did not find entries in testing), then verifies the entry is gone.
remove_server() {
    local server="$1" a file tmp failed=0
    for a in "${agents_all[@]}"; do
        [[ -n "$(registered_args "$a" "$server")" ]] || continue
        case "$a" in
            claude) claude mcp remove -s user "$server" >/dev/null 2>&1 || true ;;
            codex) codex mcp remove "$server" >/dev/null 2>&1 || true ;;
            agy) agy mcp remove "$server" >/dev/null 2>&1 || true ;;
        esac
        if [[ -n "$(registered_args "$a" "$server")" ]]; then
            case "$a" in
                claude) file="$HOME/.claude.json" ;;
                copilot) file="$(copilot_cfg)" ;;
                agy) file="$HOME/.gemini/config/mcp_config.json" ;;
                codex) file="" ;;
            esac
            if [[ -n "$file" ]]; then
                tmp="$(mktemp)"
                jq --arg s "$server" 'del(.mcpServers[$s])' "$file" >"$tmp" && cat "$tmp" >"$file"
                rm -f "$tmp"
            else
                tmp="$(mktemp)"
                awk -v s="$server" '
                    /^[[:space:]]*\[/ { h = $0; gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", h); skip = (h == "mcp_servers." s || index(h, "mcp_servers." s ".") == 1) }
                    !skip { print }
                ' "$HOME/.codex/config.toml" >"$tmp" && cat "$tmp" >"$HOME/.codex/config.toml"
                rm -f "$tmp"
            fi
        fi
        if [[ -n "$(registered_args "$a" "$server")" ]]; then
            printf "  ❌  %-8s could not remove %s\n" "$a" "$server" >&2; failed=1
        else
            printf "  🗑️   %-8s removed %s\n" "$a" "$server"
        fi
    done
    return "$failed"
}

do_uninstall() {
    local b="$1" cache
    need jq
    local image runner fw_name
    echo "==> Removing MCP bundle $b..."
    image="$(image_of "$b")"
    runner="$(runner_of "$b")"
    # The runner goes away with the skill: stop its containers, and drop its images, before that.
    if [[ -n "$image" && -f "$runner" ]] && command -v docker &>/dev/null && docker info >/dev/null 2>&1; then
        bash "$runner" down >/dev/null 2>&1 || true
        if [[ "$purge" -eq 1 ]]; then
            docker rmi "$image" >/dev/null 2>&1 && echo "  🗑️   Deleted the image ${image##*@}"
            fw_name="$(bundle_field "$b" container.firewallImage)"
            [[ -z "$fw_name" ]] || docker rmi "$fw_name" >/dev/null 2>&1 || true
        elif docker image inspect "$image" >/dev/null 2>&1; then
            echo "  ℹ️   Kept the container image; add -P to delete it"
        fi
    fi
    remove_server "$(bundle_field "$b" server)" || die "Some configs still register $(bundle_field "$b" server)"
    if [[ "$left_mode" -eq 1 ]]; then
        # The skill of a bundle that left may have left the list of skills too: the command of
        # the skills does not know it then, and rigz ai skills -p removes it.
        bash "$ROOT/modules/ai-skills/skills.sh" -u -s "$(bundle_field "$b" skill)" 2>/dev/null \
            || echo "  ℹ️   The skill $(bundle_field "$b" skill) is not in the list of skills any more (remove: rigz ai skills -p)"
    else
        bash "$ROOT/modules/ai-skills/skills.sh" -u -s "$(bundle_field "$b" skill)"
    fi
    cache="$(browser_cache "$b")"
    if [[ -d "$cache" ]]; then
        if [[ "$purge" -eq 1 ]]; then
            rm -rf "${cache:?}" "${cache:?}-compatibility"
            echo "  🗑️   Deleted ${cache/#$HOME/\~}"
        else
            echo "  ℹ️   Kept ${cache/#$HOME/\~} ($(du -shL "$cache" 2>/dev/null | cut -f1)); add -P to delete it"
        fi
    fi
}

# with_left_bundles <file>: writes the list with the bundles that left it put back, as they
# last were, so that the functions of this script can read them. A bundle that left is not put
# back when a bundle of the list has its server (it was renamed, and is installed as that one),
# or when its skill or its runner is not a plain path below the folder of the skills.
with_left_bundles() {
    local out="$1" record
    record="$(rigz_list_left_file "$MANIFEST")"
    [[ -n "$record" ]] || return 1
    jq --slurpfile r "$record" '
        . as $m
        | ($r[0].left // {} | map_values(.entry)
            | with_entries(select(.value | type == "object"))
            | with_entries(select(.key as $k | $m.bundles | has($k) | not))
            | with_entries(select(.value.server as $s | ($s | type) == "string" and ($m.bundles | any(.[]; .server == $s) | not)))
            | with_entries(select([.value.server, .value.skill, (.value.container.runner // "x")]
                | all(type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._/-]*$") and (contains("..") | not))))
          ) as $left
        | .bundles = ($left + .bundles) | .left = ($left | keys)
    ' "$MANIFEST" >"$out" 2>/dev/null
}

# left_registered <bundle>: true when an agent has a server of the bundle's name that runs the
# bundle's own package (host mode) or the runner of its skill (container mode). A person can
# register another server under the same name with npx add-mcp, and that one is theirs.
left_registered() {
    local b="$1" a args package skill
    package="$(bundle_field "$b" package)"
    skill="$(bundle_field "$b" skill)"
    [[ -n "$package" ]] || return 1
    while IFS= read -r a; do
        args="$(registered_args "$a" "$(bundle_field "$b" server)")"
        [[ -n "$args" ]] || continue
        [[ "$args" == *"$package"* || ( -n "$skill" && "$args" == *"/skills/$skill/"* ) ]] && return 0
    done < <(agent_bins)
    return 1
}

# left_bundles prints the bundles that left the list and are still installed, one per line.
left_bundles() {
    local own="$MANIFEST" tmp b
    tmp="$(mktemp)"
    if with_left_bundles "$tmp"; then
        MANIFEST="$tmp"
        while IFS= read -r b; do
            [[ -n "$b" ]] && left_registered "$b" && printf '%s\n' "$b"
        done < <(jq -r '.left[]' "$tmp")
        MANIFEST="$own"
    fi
    rm -f "$tmp"
    return 0
}

# left_note: a note, not a fault. The person decides whether a bundle that left the list goes.
left_note() {
    local gone
    gone="$(left_bundles | paste -sd' ' -)"
    [[ -z "$gone" ]] || echo "  ℹ️   Left the list and still installed: $gone (remove: rigz ai mcp -p)"
}

# do_prune uninstalls them after a question. Returns 3 when the question has nobody to answer it.
do_prune() {
    local own="$MANIFEST" tmp gone=() b rc=0
    echo "==> MCP bundles that left the list..."
    mapfile -t gone < <(left_bundles)
    if [[ ${#gone[@]} -eq 0 ]]; then
        echo "  ✅  Nothing to remove: no bundle that left the list is installed"
        return 0
    fi
    printf "  %s\n" "${gone[@]}"
    rigz_left_confirm "$assume_yes" "Uninstall these ${#gone[@]} bundle(s): the server from every agent config, and the skill?" || rc=$?
    if [[ "$rc" -eq 3 ]]; then
        return 3
    elif [[ "$rc" -ne 0 ]]; then
        echo "  Nothing was removed."
        return 0
    fi
    tmp="$(mktemp)"
    with_left_bundles "$tmp" || { rm -f "$tmp"; return 1; }
    MANIFEST="$tmp"
    left_mode=1
    for b in "${gone[@]}"; do
        (do_uninstall "$b") || rc=1
    done
    left_mode=0
    MANIFEST="$own"
    rm -f "$tmp"
    return "$rc"
}

# bundle_drifted <bundle> succeeds when an installed bundle no longer matches modules/ai-mcp/data/mcp.json: an
# installed agent lacks the pinned registration, the assets are another version, or the skill is gone.
bundle_drifted() {
    local b="$1" a want m
    m="$(bundle_mode "$b")"
    m="${m:-host}"
    for a in "${agents_all[@]}"; do
        command -v "$a" &>/dev/null || continue
        registration_ok "$b" "$a" "$m" || return 0
    done
    if [[ "$m" == container ]]; then
        docker image inspect "$(image_of "$b")" >/dev/null 2>&1 || return 0
        [[ -f "$(runner_of "$b")" ]] || return 0
        return 1
    fi
    want="$(bundle_field "$b" assets.browser)"
    [[ -z "$want" || "$(installed_browser "$b")" == "$want" ]] || return 0
    [[ -f "$HOME/.agents/skills/$(bundle_field "$b" skill)/SKILL.md" ]] || return 0
    return 1
}

# do_sync re-applies the manifest to installed bundles only. The user opted in at -i, so a pinned
# asset change downloads without asking again.
do_sync() {
    local b="$1"
    is_installed "$b" || return 0
    if bundle_drifted "$b"; then
        mode="$(bundle_mode "$b")"
        if [[ "$mode" == container ]]; then
            echo "==> $b drifted from modules/ai-mcp/data/mcp.json or from its skill; re-applying $(pin_of "$b")..."
        else
            echo "==> $b drifted from modules/ai-mcp/data/mcp.json; re-applying $(pin_of "$b")..."
        fi
        assume_yes=1
        do_install "$b"
    else
        printf "  ✅  %-12s matches modules/ai-mcp/data/mcp.json (%s)\n" "$b" "$(pin_of "$b")"
    fi
}

# bump_entry <jq path> <label> moves one pinned package to its latest npm release. The new tarball
# is downloaded into its own temp dir and only read (jq, diff), never run. It prints a review:
# integrity, new install scripts, dependency and browser-pin changes, and the changed file list.
bump_entry() {
    local path="$1" label="$2" pkg cur latest work integ tar_integ browser_new browser_old hooks
    pkg="$(jq -r "$path.package" "$MANIFEST")"
    cur="$(jq -r "$path.version" "$MANIFEST")"
    latest="$(npm view "$pkg" version 2>/dev/null || true)"
    [[ -n "$latest" ]] || { echo "  ⚠️  $label: could not read the latest $pkg release" >&2; return 1; }
    if [[ "$latest" == "$cur" ]]; then
        printf "  ✅  %-12s %s@%s is the latest release\n" "$label" "$pkg" "$cur"
        return 0
    fi
    if [[ "$dry_run" -eq 1 ]]; then
        # Name the package only when it differs from the label ("add-mcp add-mcp" said it twice);
        # rigz update copies this line into its summary.
        local name="$label"
        [[ "$pkg" == "$label" ]] || name="$label ($pkg)"
        printf "  ⬆️   %-12s %s -> %s available (review and bump: %s)\n" "$name" "$cur" "$latest" "$(advice_command "rigz ai mcp -U")"
        return 0
    fi
    printf "==> %s: %s %s -> %s\n" "$label" "$pkg" "$cur" "$latest"
    work="$(mktemp -d)"
    mkdir -p "$work/old" "$work/new"
    (cd "$work/old" && npm pack "$pkg@$cur" --silent >/dev/null 2>&1 && tar -xzf ./*.tgz) || true
    (cd "$work/new" && npm pack "$pkg@$latest" --silent >/dev/null 2>&1 && tar -xzf ./*.tgz) \
        || { rm -rf "$work"; echo "  ❌  could not download $pkg@$latest" >&2; return 1; }
    integ="$(npm view "$pkg@$latest" dist.integrity 2>/dev/null || true)"
    tar_integ="sha512-$(openssl dgst -sha512 -binary "$work"/new/*.tgz | base64 | tr -d '\n')"
    if [[ -z "$integ" || "$integ" != "$tar_integ" ]]; then
        rm -rf "$work"
        echo "  ❌  $pkg@$latest: tarball integrity $tar_integ does not match the registry (${integ:-none})" >&2
        return 1
    fi
    echo "  ✅  integrity $integ"
    hooks="$(jq -r '.scripts // {} | keys[] | select(test("^(pre|post)?install$|^prepare$"))' "$work/new/package/package.json" | paste -sd' ' -)"
    if [[ -n "$hooks" ]]; then
        echo "  ⚠️   new release declares install scripts: $hooks (rigz runs npm with --ignore-scripts; check what they do)"
    fi
    echo "  -- dependencies (old -> new):"
    diff <(jq -S '.dependencies // {}' "$work/old/package/package.json" 2>/dev/null) \
         <(jq -S '.dependencies // {}' "$work/new/package/package.json") | sed 's/^/     /' || true
    if [[ -f "$work/new/package/browser-builds.json" ]]; then
        browser_new="$(jq -r '.default | "\(.version)-\(.release)"' "$work/new/package/browser-builds.json")"
        browser_old="$(jq -r "$path.assets.browser // empty" "$MANIFEST")"
        echo "  -- browser pin: ${browser_old:-none} -> $browser_new"
        diff <(jq -S '.default' "$work/old/package/browser-builds.json" 2>/dev/null) \
             <(jq -S '.default' "$work/new/package/browser-builds.json") | sed 's/^/     /' || true
    fi
    echo "  -- changed files:"
    diff -rq "$work/old/package" "$work/new/package" 2>/dev/null | sed -E \
        -e "s|^Files $work/old/package/([^ ]+) and .* differ\$|~ \\1|" \
        -e "s|^Only in $work/old/package/?([^:]*): (.*)\$|- \\1/\\2|" \
        -e "s|^Only in $work/new/package/?([^:]*): (.*)\$|+ \\1/\\2|" \
        -e "s|^([+-]) /|\\1 |" -e 's/^/     /' | head -40 || true

    local tmp
    tmp="$(mktemp)"
    jq --arg v "$latest" --arg i "$integ" --arg br "${browser_new:-}" \
        "$path.version = \$v | $path.integrity = \$i | if \$br != \"\" then $path.assets.browser = \$br else . end" \
        "$MANIFEST" >"$tmp" && cat "$tmp" >"$MANIFEST"
    rm -f "$tmp"
    rm -rf "$work"
    echo "  ℹ️   Pinned $pkg@$latest in modules/ai-mcp/data/mcp.json (tracked file: review and commit the bump, then run: rigz ai mcp -s)"
    if [[ -n "$(jq -r "$path.skill // empty" "$MANIFEST")" ]]; then
        echo "  ℹ️   Re-check the skill against the new tools: rigz ai skill-eval ~/.agents/skills/$(jq -r "$path.skill" "$MANIFEST")"
    fi
}

# image_manifest <repository:tag> prints what the registry gives for a tag, as JSON, or nothing.
image_manifest() { docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' 2>/dev/null || true; }

# manifest_platforms reads that JSON on stdin and prints the platforms it has a build for, one per
# line. An attestation is listed as unknown/unknown and is left out.
manifest_platforms() {
    jq -r '.manifests[]?.platform | select(. != null) | "\(.os)/\(.architecture)" | select(. != "unknown/unknown")' 2>/dev/null | sort -u || true
}

# bump_image <bundle> keeps the container image pin in step with the bundle's version. The image is
# pinned by digest, and container.version records which release that digest was read for.
#   - The bundle moved to a newer release: read the digest of the tag with that version, and pin it.
#   - Same release, but the tag now gives another digest: report it and change nothing. A tag that
#     moves under one version is either a rebuild or a tampered image, and only a person can tell.
# Nothing is pulled or run: the registry is asked for a digest.
bump_image() {
    local b="$1" image repo cur ver pinned_for new tmp manifest platform has
    image="$(image_of "$b")"
    [[ -n "$image" ]] || return 0
    repo="${image%@*}"
    cur="${image#*@}"
    ver="$(bundle_field "$b" version)"
    pinned_for="$(bundle_field "$b" container.version)"
    if ! command -v docker &>/dev/null; then
        printf "  ⚠️   %-12s container image pin not checked: docker is missing\n" "$b"
        return 0
    fi
    manifest="$(image_manifest "$repo:$ver")"
    new="$(jq -r '.digest // empty' <<<"$manifest" 2>/dev/null || true)"
    if [[ -z "$new" ]]; then
        if [[ "$pinned_for" == "$ver" ]]; then
            printf "  ⚠️   %-12s could not read the digest of %s:%s (no network, or the tag is gone); the pin stays\n" "$b" "$repo" "$ver"
        else
            printf "  ⚠️   %-12s no image %s:%s yet: container mode stays on the image of %s until one is published\n" "$b" "$repo" "$ver" "${pinned_for:-an earlier release}"
        fi
        return 0
    fi
    if [[ "$pinned_for" == "$ver" ]]; then
        if [[ "$new" == "$cur" ]]; then
            printf "  ✅  %-12s container image %s:%s is the pinned digest\n" "$b" "$repo" "$ver"
            return 0
        fi
        printf "  ⚠️   %-12s the tag %s:%s now gives another digest than the pin\n" "$b" "$repo" "$ver"
        printf "        pinned: %s\n        tag:    %s\n" "$cur" "$new"
        echo "        Nothing was changed. A tag that moves under one version needs a look at the image before"
        echo "        you accept it; to accept, set container.image in modules/ai-mcp/data/mcp.json to the new digest."
        return 1
    fi
    # A new release may be built for other platforms than the one modules/ai-mcp/data/mcp.json names.
    platform="$(platform_of "$b")"
    has="$(manifest_platforms <<<"$manifest")"
    if [[ -n "$platform" && -n "$has" ]] && ! grep -qxF "$platform" <<<"$has"; then
        printf "  ⚠️   %-12s the image %s:%s has no build for %s (it has: %s)\n" "$b" "$repo" "$ver" "$platform" "$(paste -sd' ' - <<<"$has")"
        echo "        Nothing was changed. Set container.platform in modules/ai-mcp/data/mcp.json to one of them, or remove"
        echo "        it when every machine finds its own build, then run: rigz ai mcp -U"
        return 1
    fi
    if [[ "$dry_run" -eq 1 ]]; then
        printf "  ⬆️   %-12s container image for %s is available (%s); bump with: %s\n" "$b" "$ver" "${new:0:19}..." "$(advice_command "rigz ai mcp -U")"
        return 0
    fi
    tmp="$(mktemp)"
    jq --arg b "$b" --arg i "$repo@$new" --arg v "$ver" \
        '.bundles[$b].container.image = $i | .bundles[$b].container.version = $v' "$MANIFEST" >"$tmp" && cat "$tmp" >"$MANIFEST"
    rm -f "$tmp"
    printf "  -- container image (%s -> %s):\n     - %s\n     + %s\n" "${pinned_for:-?}" "$ver" "$cur" "$new"
    echo "  ℹ️   Pinned $repo:$ver by digest in modules/ai-mcp/data/mcp.json (review and commit, then run: rigz ai mcp -s)"
    if [[ -n "$platform" && "$(grep -c . <<<"$has")" -gt 1 ]]; then
        echo "  ℹ️   The image now has builds for: $(paste -sd' ' - <<<"$has"). container.platform still names $platform;"
        echo "        remove it from modules/ai-mcp/data/mcp.json to let each machine run its own build."
    fi
}

do_update_pins() {
    local b="$1" rc=0
    need jq
    # The pins of rigz are raised in the file of this module. A bundle of an overlay has its
    # pins in the overlay, and its author raises them there.
    MANIFEST="$MANIFEST_OWN"
    if [[ -n "$b" && "$(jq -r --arg b "$b" '.bundles | has($b)' "$MANIFEST")" != true ]]; then
        echo "  ❌  $b is a bundle of an overlay: raise its pins in the file of the overlay." >&2
        return 1
    fi
    need npm openssl tar
    echo "==> Checking MCP bundle pins (modules/ai-mcp/data/mcp.json)..."
    bump_entry ".addMcp" "add-mcp" || rc=1
    if [[ -n "$b" ]]; then
        bump_entry ".bundles[\"$b\"]" "$b" || rc=1
        bump_image "$b" || rc=1
    else
        while IFS= read -r b; do
            bump_entry ".bundles[\"$b\"]" "$b" || rc=1
            bump_image "$b" || rc=1
        done < <(bundle_names)
    fi
    return "$rc"
}

actions=()
bundle=""
assume_yes=0
left_mode=0
purge=0
dry_run=0
mode=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -l|--list) actions+=(list); shift ;;
        -i|--install) actions+=(install); shift ;;
        -c|--check) actions+=(check); shift ;;
        -t|--test) actions+=(test); shift ;;
        -u|--uninstall) actions+=(uninstall); shift ;;
        -p|--prune) actions+=(prune); shift ;;
        -P|--purge) purge=1; shift ;;
        -m|--mode)
            [[ $# -ge 2 ]] || die "-m needs a mode: host or container"
            case "$2" in
                host|container) mode="$2" ;;
                *) die "Unknown mode: $2 (host or container)" ;;
            esac
            shift 2
            ;;
        -s|--sync) actions+=(sync); shift ;;
        -U|--update-pins) actions+=(update-pins); shift ;;
        -n|--dry-run) dry_run=1; shift ;;
        -y|--yes) assume_yes=1; shift ;;
        -h|--help) show_usage; exit 0 ;;
        -*) echo "Unknown argument: $1" >&2; show_usage >&2; exit 2 ;;
        *) [[ -z "$bundle" ]] || die "Only one bundle at a time"; bundle="$1"; shift ;;
    esac
done
[[ ${#actions[@]} -gt 0 ]] || actions=(list)

need jq
[[ -f "$MANIFEST" ]] || die "Missing $MANIFEST"
mapfile -t agents_all < <(agent_bins)
if [[ -n "$bundle" && -z "$(bundle_field "$bundle" package)" ]]; then
    die "Unknown bundle: $bundle (known: $(bundle_names | paste -sd' ' -))"
fi

status=0
for action in "${actions[@]}"; do
    case "$action" in
        list) do_list; left_note ;;
        check)
            if [[ -n "$bundle" ]]; then
                do_check "$bundle" || status=1
            else
                while IFS= read -r b; do do_check "$b" || status=1; done < <(bundle_names)
                left_note
            fi
            ;;
        sync)
            if [[ -n "$bundle" ]]; then
                do_sync "$bundle" || status=1
            else
                while IFS= read -r b; do do_sync "$b" || status=1; done < <(bundle_names)
            fi
            ;;
        update-pins) do_update_pins "$bundle" || status=1 ;;
        prune)
            prune_rc=0
            do_prune || prune_rc=$?
            # 3: the question had nobody to answer it, and nothing was removed.
            [[ "$prune_rc" -eq 3 ]] && exit 3
            [[ "$prune_rc" -eq 0 ]] || status=1
            ;;
        install|test|uninstall)
            [[ -n "$bundle" ]] || die "-${action:0:1} needs a bundle name (known: $(bundle_names | paste -sd' ' -))"
            case "$action" in
                install) do_install "$bundle" ;;
                test) do_test "$bundle" ;;
                uninstall) do_uninstall "$bundle" ;;
            esac
            ;;
    esac
done
exit "$status"
