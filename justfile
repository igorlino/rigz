set shell := ["bash", "-euo", "pipefail", "-c"]

version := `git describe --tags --always --dirty 2>/dev/null || echo dev`

# The lint scripts are scripts of rigz, and a script of rigz takes these two paths from its caller.
export RIGZ_ROOT := justfile_directory()
export RIGZ_LIB := justfile_directory() / "lib"

# A bare `just` lists the recipes. Private, so it is not a row of its own listing.
_default:
    @just --list --unsorted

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
    #!/usr/bin/env bash
    set -euo pipefail
    for t in tests/shell/test-*.sh modules/*/tests/test-*.sh; do
        [[ -f "$t" ]] || continue
        echo "== $t"
        bash "$t"
    done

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

[doc('Build every release archive locally, without publishing anything (needs goreleaser)')]
[group('build')]
snapshot:
    goreleaser release --snapshot --clean --skip=publish,announce

[doc('Fail when a pinned tool version cannot be read, or two pins of one tool disagree')]
[group('check')]
pins-check:
    python3 scripts/pins.py check

[doc('Fail when a file names a host, an address or a private name that must not be public')]
[group('check')]
names-check:
    bash scripts/check-names.sh

[doc('Scan every commit for a secret with gitleaks, as the secrets job of CI does; a finding names the file and the line, never the value')]
[group('check')]
secrets-check:
    gitleaks git --no-banner --redact .

[doc('Everything CI runs: format check, Markdown lint, ShellCheck, idiom lint, vet, Go tests, build, shell tests, tool pins, names')]
[group('check')]
ci: fmt-check md-lint sh-lint idiom-lint vet test build sh-test pins-check names-check
