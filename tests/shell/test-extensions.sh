#!/usr/bin/env bash
# The four extension points, each with a stand-in owner: a script of rigz sources the file of the
# owner and does what its functions say, and without an owner it does what rigz itself does.
# The test sets RIGZ_EXTENSIONS as rigz does for a script (docs/design.md, "Extension points").
set -euo pipefail

ROOT="${RIGZ_ROOT:?run this test with: just sh-test}"
export RIGZ_ROOT="$ROOT" RIGZ_LIB="$ROOT/lib"
passed=0
failed=0
ok() { passed=$((passed + 1)); printf "  ✔ %s\n" "$1"; }
bad() { failed=$((failed + 1)); printf "  ✖ %s\n    %s\n" "$1" "${2:-}" >&2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
unset RIGZ_EXTENSIONS RIGZ_MODULE_PATHS

# owner <point> <name>: write the file of an owner from standard input and print its path.
owner() {
    mkdir -p "$tmp/$2/ext"
    cat > "$tmp/$2/ext/$1.sh"
    printf '%s\n' "$tmp/$2/ext/$1.sh"
}
# with <point> <file> <command...>: run a command with one owner on the point.
with() {
    local point="$1" file="$2"
    shift 2
    RIGZ_EXTENSIONS="$point"$'\t'"$file" "$@"
}

# ---- ai.launch-route ---------------------------------------------------------------------
claude=(bash "$ROOT/modules/ai-launchers/claude.sh")
route="$(owner ai.launch-route route <<'EXT'
# shellcheck shell=bash
launch_route() {
    [[ "$1" == claude ]] || return 1
    case "${TEST_ROUTE:-gateway}" in
        direct) return 1 ;;
        broken) echo "the gateway is not signed in" >&2; return 3 ;;
    esac
    LAUNCH_CMD=(gateway-cli run claude)
    LAUNCH_ENV+=("GATEWAY=on")
    LAUNCH_ARGS+=(--via gateway)
}
launch_route_usage_url() { [[ "$1" == claude ]] && echo "https://example.com/usage"; }
launch_route_check() { printf "  ✅  %-18s %s\n" "launch route" "gateway of the test"; }
EXT
)"
plain="$("${claude[@]}" -r -n -s none 2>&1)"
routed="$(with ai.launch-route "$route" "${claude[@]}" -r -n -s none 2>&1)"
direct="$(TEST_ROUTE=direct with ai.launch-route "$route" "${claude[@]}" -r -n -s none 2>&1)"
broken="$(TEST_ROUTE=broken with ai.launch-route "$route" "${claude[@]}" -r -n -s none 2>&1)" && brc=0 || brc=$?
other="$(with ai.launch-route "$route" bash "$ROOT/modules/ai-launchers/copilot.sh" -r -n -s none 2>&1)"
if [[ "$plain" == "claude --settings "* && "$routed" == "GATEWAY=on gateway-cli run claude --settings "*" --via gateway" \
    && "$direct" == "$plain" && "$brc" -eq 3 && "$broken" == *"not signed in"* && "$other" == "copilot --no-sandbox" ]]; then
    ok "1. the owner of ai.launch-route changes the program, the environment and the arguments, or leaves the agent direct, or stops the launch"
else
    bad "1. launch route" "plain=$plain | routed=$routed | direct=$direct | brc=$brc $broken | other=$other"
fi
url="$(with ai.launch-route "$route" "${claude[@]}" -p 2>&1)"
named="$(CLAUDE_USAGE_URL=https://example.com/mine with ai.launch-route "$route" "${claude[@]}" -p 2>&1)"
check="$(RIGZ_DOCTOR_SKIP_SBX=1 with ai.launch-route "$route" "${claude[@]}" -c 2>&1 || true)"
if [[ "$url" == "https://example.com/usage" && "$named" == "https://example.com/mine" && "$check" == *"launch route"*"gateway of the test"* ]]; then
    ok "1b. the route gives the usage page unless the caller named one, and a line of the check"
else
    bad "1b. usage page and check of the route" "url=$url | named=$named | $check"
fi

# ---- sbx.kit -----------------------------------------------------------------------------
mkdir -p "$tmp/kit-owner/kit"
echo "# the kit of the test" > "$tmp/kit-owner/kit/ai-sandbox.yaml"
kit="$(owner sbx.kit kit-owner <<'EXT'
# shellcheck shell=bash
sbx_kit_dir() { printf '%s\n' "$TEST_KIT"; }
sbx_kit_agents() { printf 'claude\ncopilot\n'; }
sbx_kit_args() {
    if [[ -n "${TEST_KIT_BROKEN:-}" ]]; then echo "the workspace is not set" >&2; return 3; fi
    printf 'workspace_url=https://example.com/ws\n'
}
sbx_kit_setup() { echo "setup of the kit: $*"; }
sbx_kit_verify() { echo "verify of the kit: $*"; return 7; }
EXT
)"
export TEST_KIT="$tmp/kit-owner/kit"
cd "$tmp"
run="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/run.sh" -a claude -n 2>&1)"
none="$(bash "$ROOT/modules/sbx/run.sh" -a claude -n 2>&1)"
codex="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/run.sh" -a codex -n 2>&1)" && crc=0 || crc=$?
builtin_run="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/run.sh" -a codex -b -n 2>&1)" && bbrc=0 || bbrc=$?
hostauth="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/run.sh" -a claude -H -n 2>&1)" && hrc=0 || hrc=$?
notready="$(TEST_KIT_BROKEN=1 with sbx.kit "$kit" bash "$ROOT/modules/sbx/run.sh" -a claude -n 2>&1)" && nrc=0 || nrc=$?
if [[ "$run" == *" $TEST_KIT --kit-arg agent=claude --kit-arg workspace_url=https://example.com/ws "* \
    && "$none" == *" $ROOT/modules/sbx/assets/ai-sandbox --kit-arg agent=claude -e "* \
    && "$crc" -eq 1 && "$codex" == *"has no agent 'codex' (it has: claude copilot)"* && "$bbrc" -eq 0 && "$builtin_run" != *"$TEST_KIT"* \
    && "$hrc" -eq 1 && "$hostauth" == *"has its own credentials"* && "$nrc" -eq 3 && "$notready" == *"workspace is not set"* ]]; then
    ok "2. the owner of sbx.kit gives the kit, its agents and its arguments to sbx run"
else
    bad "2. sbx run with a kit" "run=$run | none=$none | crc=$crc $codex | bbrc=$bbrc | hrc=$hrc $hostauth | nrc=$nrc $notready"
fi
build="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/build.sh" -n 2>&1)"
pins="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/build.sh" -u -n 2>&1)" && prc=0 || prc=$?
setup="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/setup.sh" -n one 2>&1)" && src=0 || src=$?
verify="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/verify.sh" -a claude 2>&1)" && vrc=0 || vrc=$?
rm "$TEST_KIT/ai-sandbox.yaml"
nofile="$(with sbx.kit "$kit" bash "$ROOT/modules/sbx/run.sh" -a claude -n 2>&1)" && frc=0 || frc=$?
if [[ "$build" == "docker buildx build -f $TEST_KIT/ai-sandbox.yaml "*" $TEST_KIT" && "$prc" -eq 4 && "$pins" == *"keeps its own versions"* \
    && "$src" -eq 0 && "$setup" == "setup of the kit: -n one" && "$vrc" -eq 7 && "$verify" == "verify of the kit: -a claude" \
    && "$frc" -ne 0 && "$nofile" == *"has no ai-sandbox.yaml"* ]]; then
    ok "2b. sbx build uses the kit of the owner, and its setup and its verify run in the place of those of rigz"
else
    bad "2b. sbx build, setup and verify with a kit" "build=$build | prc=$prc $pins | src=$src $setup | vrc=$vrc $verify | frc=$frc $nofile"
fi
cd "$ROOT"

# ---- sec.fleet-host ----------------------------------------------------------------------
fleet_root="$tmp/fleet"
for name in alpha beta; do
    mkdir -p "$fleet_root/$name"
    git -C "$fleet_root/$name" init -q
    git -C "$fleet_root/$name" remote add origin "git@example.com:team/apps/$name.git"
    echo '{"name": "x"}' > "$fleet_root/$name/package.json"
    git -C "$fleet_root/$name" add -A
    git -C "$fleet_root/$name" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -q -m one
done
host="$(owner sec.fleet-host host <<'EXT'
# shellcheck shell=bash
fleet_host_name() { echo "TestHost"; }
fleet_host_base() { echo "https://example.com/"; }
fleet_host_scope() { [[ "$1" == apps ]] && printf 'team/apps\nteam/apps\n'; return 0; }
fleet_host_list() {
    if [[ -n "${TEST_HOST_DOWN:-}" ]]; then echo "no token" >&2; return 1; fi
    echo "asked: $1" >> "$TEST_HOST_LOG"
    printf 'team/apps/alpha\nteam/apps/beta\nteam/apps/gamma\n'
}
EXT
)"
export TEST_HOST_LOG="$tmp/host.log" NO_COLOR=1
fleet=(bash "$ROOT/modules/sec-fleet/fleet.sh" -r "$fleet_root" -a -R)
out="$(with sec.fleet-host "$host" "${fleet[@]}" -D apps 2>&1)" && rc=0 || rc=$?
json="$(with sec.fleet-host "$host" "${fleet[@]}" -D apps -j 2>/dev/null)"
md="$(with sec.fleet-host "$host" "${fleet[@]}" -D apps -m 2>/dev/null)"
down="$(TEST_HOST_DOWN=1 with sec.fleet-host "$host" "${fleet[@]}" -D apps 2>&1)" && drc=0 || drc=$?
if [[ "$rc" -eq 0 && "$out" == *"1 remote TestHost repository(s) in 'team/apps' not cloned locally"* && "$out" == *"https://example.com/team/apps/gamma"* \
    && "$(cat "$TEST_HOST_LOG")" == *"asked: team/apps"* && "$(jq -r '.missingRemoteRepos | join(",")' <<<"$json")" == "team/apps/gamma" \
    && "$(jq -r '.remoteHostBase' <<<"$json")" == "https://example.com/" && "$md" == *'`https://example.com/team/apps/gamma`'* \
    && "$drc" -eq 0 && "$down" == *"TestHost could not be asked"* && "$down" == *"no token"* ]]; then
    ok "3. the owner of sec.fleet-host lists the repositories, names the host and maps a name of -D"
else
    bad "3. fleet host" "rc=$rc $(tail -n 6 <<<"$out") | json=$(jq -c '{missingRemoteRepos, remoteHostBase}' <<<"$json") | drc=$drc $(tail -n 3 <<<"$down")"
fi

# ---- pkg.credentials ---------------------------------------------------------------------
one="$(owner pkg.credentials cred-one <<'EXT'
# shellcheck shell=bash
# The pause is the test: an owner that still prints after the match must not be left out.
pkg_credentials_tools() { echo go; sleep 0.1; echo node; }
pkg_credentials_check() { echo "  ✅  one checked $1"; }
pkg_credentials_write() {
    if [[ "${RIGZ_DRY_RUN:-}" == 1 ]]; then echo "  one would write for $1"; return 0; fi
    echo "wrote $1" > "$HOME/one-$1"
    echo "  one wrote for $1"
}
EXT
)"
two="$(owner pkg.credentials cred-two <<'EXT'
# shellcheck shell=bash
pkg_credentials_tools() { echo go; }
pkg_credentials_check() { echo "  ❌  two has no file for $1"; return 1; }
pkg_credentials_write() { echo "  two needs a sign-in"; return 3; }
EXT
)"
both="pkg.credentials"$'\t'"$one"$'\n'"pkg.credentials"$'\t'"$two"
go_none="$(bash "$ROOT/modules/tool-go/go.sh" -r 2>&1)" && grc=0 || grc=$?
go_dry="$(RIGZ_EXTENSIONS="$both" bash "$ROOT/modules/tool-go/go.sh" -r -n 2>&1)" && drc=0 || drc=$?
dry_wrote="$( [[ -e "$HOME/one-go" ]] && echo yes || echo no)"
go_write="$(RIGZ_EXTENSIONS="$both" bash "$ROOT/modules/tool-go/go.sh" -r 2>&1)" && wrc=0 || wrc=$?
node_write="$(RIGZ_EXTENSIONS="$both" bash "$ROOT/modules/tool-node/node.sh" -r 2>&1)" && nrc=0 || nrc=$?
check="$(RIGZ_EXTENSIONS="$both" bash -c 'source "$RIGZ_LIB/pkg-credentials.sh"; pkg_credentials_run check go; echo "rc=$?"; pkg_credentials_run check node; echo "rc=$?"; pkg_credentials_any rust || echo "nobody for rust"')"
if [[ "$grc" -eq 0 && "$go_none" == *"nothing to write"* && "$go_dry" == *"one would write for go"* && "$dry_wrote" == no \
    && "$wrc" -eq 3 && "$go_write" == *"one wrote for go"*"two needs a sign-in"* && -f "$HOME/one-go" \
    && "$nrc" -eq 0 && "$node_write" == *"one wrote for node"* && "$node_write" != *"two"* \
    && "$check" == *"one checked go"*"two has no file for go"*"rc=1"*"one checked node"*"rc=0"*"nobody for rust"* ]]; then
    ok "4. every owner of pkg.credentials is asked for its tools, in a shell of its own, and the worst result counts"
else
    bad "4. package credentials" "grc=$grc $go_none | drc=$drc $go_dry | wrc=$wrc $go_write | nrc=$nrc $node_write | $check"
fi

printf "extension point tests: %d passed, %d failed\n" "$passed" "$failed"
[[ "$failed" -eq 0 ]]
