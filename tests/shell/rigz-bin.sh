# shellcheck shell=bash
# rigz-bin.sh: sourced by a shell test that runs a command of the binary. The apps group is run
# by the binary, so a test of it needs one; the scripts behind it are the real ones.
#
#   rigz_test_bin <folder of the test>
#
# sets RIGZ to the binary of `just build`, or to a fresh build when Go is there, and fails when
# the machine has neither: a missing binary is an error, not a skip. The state, the configuration
# and the cache of rigz go below the folder of the test, so a test never touches those of the
# person. RIGZ_TEST_BIN names the same binary for tests/shell/rigz-step.sh.
rigz_test_bin() {
    # The machine of a test has a desktop, as that of a person has: a CI runner and a container
    # have none, and the modules of the desktop would be disabled there. A test of a machine
    # without one sets the variable itself (tests/shell/test-host.sh).
    export RIGZ_PLATFORM_DESKTOP="${RIGZ_PLATFORM_DESKTOP:-1}"
    RIGZ="$RIGZ_ROOT/rigz"
    if [[ ! -x "$RIGZ" ]]; then
        if ! command -v go >/dev/null 2>&1; then
            echo "  ✖ this test needs the rigz binary: build it (just build), or install Go" >&2
            exit 1
        fi
        RIGZ="$1/rigz-bin/rigz"
        mkdir -p "$1/rigz-bin"
        (cd "$RIGZ_ROOT" && go build -o "$RIGZ" ./cmd/rigz)
    fi
    export RIGZ_TEST_BIN="$RIGZ"
    export XDG_STATE_HOME="$1/xdg/state" XDG_CONFIG_HOME="$1/xdg/config" XDG_CACHE_HOME="$1/xdg/cache"
}
