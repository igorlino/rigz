# Changelog

Notable changes to `rigz`.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

### Added

- The `rigz` binary for macOS and WSL2, with its modules inside: the groups `ai`, `apps`, `sbx`, `sec` and `tool`.
- `rigz setup`, `rigz doctor` and `rigz update`, which run the hooks of every enabled module, with one set of exit codes and reserved flags for every command.
- The app catalog of each system, and a version and a `sha256` for every file that a script downloads.
- Overlays: modules that are not part of `rigz`, registered after an approval at a terminal, with four extension points.
- `rigz migrate`, which moves a machine from the old tool (`tz`) and deletes nothing.
- The `rigz-cli` skill for coding agents, with scenarios and a grader in `evals/`.
- The release workflow with build provenance, and the script that writes the Homebrew formula.
