set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments

version := `git describe --tags --always --dirty 2>/dev/null || echo dev`

# The lint scripts are scripts of rigz, and a script of rigz takes these two paths from its caller.
export RIGZ_ROOT := justfile_directory()
export RIGZ_LIB := justfile_directory() / "lib"

# A bare `just` shows the recipes with justz, from just/commands.json; without justz it is the
# plain listing. Private, so it is not a row of its own listing.
_default:
    @if command -v justz >/dev/null 2>&1; then justz help; else just --list --unsorted; fi

[doc('The recipes of this repository, or the focused docs of one (help [recipe]); -j emits JSON')]
[group('core')]
[no-exit-message]
help *ARGS:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v justz >/dev/null || { echo "justz not found: brew trust --formula igorlino/tap/justz && brew install igorlino/tap/justz" >&2; exit 1; }
    if [[ $# -eq 0 ]]; then exec justz help --expanded; fi
    exec justz help "$@"

[doc('Check that each recipe has a [doc] line that matches just/commands.json, and that the file is sorted')]
[group('core')]
check:
    @command -v justz >/dev/null || { echo "justz not found: brew trust --formula igorlino/tap/justz && brew install igorlino/tap/justz" >&2; exit 1; }
    justz check
    justz fmt --check

[doc('Check formatting (fails on unformatted files)')]
[group('check')]
fmt-check:
    #!/usr/bin/env bash
    set -euo pipefail
    out="$(gofmt -l .)"
    if [[ -n "$out" ]]; then
        echo "gofmt needed:" >&2
        echo "$out" >&2
        exit 1
    fi

[doc('Format all Go files')]
[group('check')]
fmt:
    gofmt -w .

[doc('Lint the Markdown files with rumdl and the rules in .rumdl.toml')]
[group('check')]
md-lint:
    @command -v rumdl >/dev/null || { echo "rumdl not found: install it, see https://github.com/rvben/rumdl#installation" >&2; exit 1; }
    rumdl check .

[doc('Apply the rumdl fixes to the Markdown files (rewrites them)')]
[group('check')]
md-fix:
    @command -v rumdl >/dev/null || { echo "rumdl not found: install it, see https://github.com/rvben/rumdl#installation" >&2; exit 1; }
    rumdl fmt .

[doc('Run ShellCheck on every shell script with the policy in .shellcheckrc, where each finding fails')]
[group('check')]
sh-lint:
    bash lib/lint/lint-shell.sh

[doc('Fail on a shell call that a lesson forbids and ShellCheck does not report')]
[group('check')]
idiom-lint:
    bash lib/lint/lint-idioms.sh

[doc('Run the shell tests: tests/shell, and the tests folder of every module')]
[group('check')]
sh-test:
    bash scripts/sh-tests.sh

[doc('Run go vet')]
[group('check')]
vet:
    go vet ./...

[doc('Run the unit tests')]
[group('check')]
test:
    go test ./...

[doc('Build the rigz binary into ./rigz')]
[group('build')]
build:
    go build -ldflags "-X main.version={{ version }}" -o rigz ./cmd/rigz

[doc('Write the README banner and the demo of the website again, from the output of the binary')]
[group('build')]
banner: build
    #!/usr/bin/env bash
    set -euo pipefail
    bash scripts/banner-demo.sh > docs/assets/banner.txt
    bash scripts/banner-demo.sh -s > site/demo.js
    bash scripts/banner-demo.sh -o > docs/assets/overlay.txt
    regular="$(./rigz pkg fetch meslo-regular -m tool-omz)"
    bold="$(./rigz pkg fetch meslo-bold -m tool-omz)"
    cd scripts/banner
    go run . -regular "$regular" -bold "$bold" ../../docs/assets/banner.txt ../../docs/assets/banner.svg
    go run . -form narrow -regular "$regular" -bold "$bold" ../../docs/assets/banner.txt ../../docs/assets/banner-narrow.svg

[doc('Build every release archive locally, without publishing anything (needs goreleaser)')]
[group('build')]
snapshot:
    goreleaser release --snapshot --clean --skip=publish,announce

[doc('Run the dev container Features for real in throwaway containers (needs Docker and some minutes)')]
[group('check')]
feature-test:
    bash scripts/test-feature.sh

[doc('Fail when a pinned tool version cannot be read, or two pins of one tool disagree')]
[group('check')]
pins-check:
    python3 scripts/pins.py check

[doc('List the pinned downloads of the modules whose source has a newer one, and the ones held with a reason; run it before a release')]
[group('check')]
pins-stale:
    python3 scripts/module-pins.py stale

[doc('Raise one pinned download of a module, after the checks a program can make: new version, addresses, sha256 and sizes, in every file that holds the pin')]
[group('build')]
pin-raise name *args:
    python3 scripts/module-pins.py raise "$@"

[doc('Fail when a file names a host, an address or a private name that must not be public')]
[group('check')]
names-check:
    bash scripts/check-names.sh

[doc('Scan every commit for a secret with gitleaks, as the secrets job of CI does')]
[group('check')]
secrets-check:
    gitleaks git --no-banner --redact .

[doc('Everything CI runs: recipe docs, format, lints, vet, Go tests, build, shell tests, tool pins, names')]
[group('check')]
ci: check fmt-check md-lint sh-lint idiom-lint vet test build sh-test pins-check names-check
