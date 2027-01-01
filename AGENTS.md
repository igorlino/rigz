# AGENTS.md

Instructions for an agent that works on this repository.

## What this is

`rigz` is a Go binary that sets up, checks and repairs a developer machine on macOS, Linux and WSL2.
[docs/design.md](docs/design.md) is the design and the contract: read the section for the part you change, and change the document in the same commit when the behaviour changes.
The pages for users in `docs/` say what `rigz` does today, and each fact has one page: [docs/writing-docs.md](docs/writing-docs.md) names the page to change.
A page for users never names a command or a flag that is not built.

## Layout

- `cmd/rigz/`: the main package.
- `internal/`: the engine.
  `internal/exit` holds the exit codes of every command, `internal/module` loads the modules in the order of what they require, `internal/engine` runs one hook of one module, `internal/config` reads the local file, `internal/registry` reads the manifests, `internal/coreroot` unpacks the embedded files, and `internal/gen` writes the justfiles and the merged registry for `just` and `justz`.
- `modules/<id>/`: one module.
  `module.json` is its manifest, `<command>.sh` is the entry script of a command, `<command>.<os>.sh` is a part for one system, `hooks/<hook>.sh` is its part of `rigz setup`, `rigz doctor` and `rigz update` (`check`, `install`, `configure`, `update`, `uninstall`), and `lib/`, `data/`, `assets/`, `shell/init.zsh`, `skills/` and `tests/` hold the rest.
  "File conventions" in the design describes the folder.
- `lib/`: the shared shell library; `lib/platform.sh` is the only file that asks which system this is.
  Linux is not WSL2: a server, a container and a CI runner have no Windows host and no desktop.
  A module or a command that needs one says so in `host` of its manifest (`windows`, `desktop`); a script asks `platform_has_windows_host` or `platform_has_desktop` before one path that needs it.
  A test that runs the binary has a desktop (`tests/shell/rigz-bin.sh`); a test of another machine sets `RIGZ_PLATFORM_WSL` and `RIGZ_PLATFORM_DESKTOP` itself.
  `lib/engine.sh` is what a hook reports with (`hook_exit`, `hook_run`, `hook_note`) and what a script runs a command as root with (`run_elevated`).
  `lib/registry.sh` reads the manifests for shell code, and `lib/lint/` holds the lints with their patterns and lessons.
- `bootstrap/`: the two scripts that run on a new machine, before `rigz` is installed.
- `embed.go`: embeds `modules/`, `lib/` and `bootstrap/` in the binary.
- `schema/module.schema.json`: the schema of a manifest.
- `justfile` and `just/commands.json`: the recipes of this repository and their documentation, which `justz` renders (`just`, `just help <recipe>`).
  A new recipe needs a `[doc]` line and an entry with the same text in `just/commands.json`, or `just check` fails.
  Put what it needs and changes in `detail`, and run `justz fmt`.
  This registry is about the repository only: a command of `rigz` is documented in the manifest of its module.
- `scripts/`: checks of this repository, not commands of `rigz`.
  When a key of a data list gets a new name, name the pair in `renamed` of the list in the manifest (`"renamed": {"old": "new"}`): a file of an overlay that names the old key is told, and what the old key installed is not offered for removal.
  A test that makes a shim of `justz` sets `JUSTZ_SHIM_DIR` and `JUSTZ_CONFIG_DIR` to folders of the test (`tests/shell/test-names.sh`): without them `justz` writes the shim and its list into the home folder of the person.
  A test that runs the binary uses `./rigz` when it is there, so build it first (`just build`) when a test is run alone after a change of Go code.
  A test that runs a script without a `brew` stub must not reach the Homebrew of the machine: `ensure_brew_in_path` searches fixed places, whatever `PATH` and `HOME` are, so `just sh-test` sets `RIGZ_BREW_PLACES` to nothing, and a test that is run alone must set it too.
  `scripts/test-feature.sh` runs the dev container Features (`features/src/rigz`, `features/src/rigz-agents`) for real in throwaway containers; it needs Docker.
  `scripts/first-run.sh` is a real first run (bootstrap, setup, doctor) for a CI runner or a throwaway container; it changes the machine, so never run it on the computer of a person.
  What the check hook of a module calls a fault, its install or configure hook must be able to repair; what only a person can do ends the hook with `needs-person`.
- `tests/shell/`: the shell tests that span modules or test `lib/`; `modules/<id>/tests/` holds the tests of one module.
  `just sh-test` runs both, and a test takes the root from `RIGZ_ROOT`, which `just` sets.
  It runs several tests at a time (`scripts/sh-tests.sh`), so a test must keep every file below its own temporary folder and must not need a fixed port or a fixed path.
- `skills/rigz-cli/`: the skill for agents that use `rigz`, written by hand.
  It teaches judgment and takes the facts from `rigz help -j`; a command or a flag in it that no manifest declares fails `tests/shell/test-skill-docs.sh`.
- `skills/rigz-overlay-authoring/`: the skill for agents that write or change an overlay, written by hand and checked by the same test.
  It is optional (`metadata.scope: optional`): `rigz ai skills -i -s rigz-overlay-authoring` installs it.
  Its `assets/` holds the files of `templates/overlay` as they are (the justfile, `config/commands.json`, `ci/check.yml`), because an installed `rigz` has no checkout; the test fails when they differ, so change both together.
  A fact in it was run before it was written: a rule that `rigz module check` does not enforce is named as such.
- `evals/`: scenarios that test the skill, and the grader of a run (`evals/README.md`).
  An agent mistake with `rigz` becomes a scenario and a correction of the skill in one change.
- `internal/datalist/`: how a module of an overlay changes a data list of another module.
  An entry of an overlay is checked in `internal/datalist` before a script reads it: a script may trust a key to be one plain name, and the fields in `required` to be there.
  A list that people will want to change is named in `lists` of the manifest of its owner, and its script takes the path from `rigz_list` (`lib/lists.sh`); a script that writes the list writes the file of the module.
- `internal/migrate/`: what `rigz migrate` finds and does; it copies and keeps, and deletes nothing.
- `site/`: the website, plain files with no build step; the workflow `pages` publishes it with `llms.txt`.
  `site/demo.js`, `docs/assets/banner.txt` and the two pictures of the banner are written by `just banner` from the output of the binary on `tests/fixtures/banner`, never by hand.
  `docs/assets/overlay.txt`, the terminal under "Your own tool on top", is written by it too, from the overlay of `tests/fixtures/overlay-demo`; that needs `just` and `justz`.
  `scripts/banner/` draws the pictures; it is a Go module of its own, so that the binary of `rigz` depends on no font library.
- `docs/overlays.md`: how a personal, a company or a public repository builds on `rigz` as an overlay, and what belongs where.
- `docs/design.md`: the design, with "State of the implementation" for what differs from it.
  Change that section in the same commit as the behaviour.

A setting of a script is `RIGZ_<NAME>`.
`internal/engine/oldenv.go` lists the names that the old tool read as `TZ_<NAME>`; add no name to it, it is for old machines only.
A line that the old tool wrote on disk with the mark "managed by toolz" keeps its text, because the tool commands find their own lines by it.
A release is made by the workflow on a tag, never from a machine; `scripts/render-formula.sh` writes the formula.
Before a tag, the commit needs a run of `ci` in which every job passed, none left out (`scripts/release-gate.sh` stops the release without one): when its push left jobs out, start one with `gh workflow run ci.yml`.
Before a tag, also run `just pins-stale`: each pin is the newest, or has a `hold` with a reason; judge and raise a pin, and judge a pull request of an updater, as "Upstream updates" in [docs/security.md](docs/security.md) says.
The workflow `feature` publishes the dev container Features to `ghcr.io/igorlino/rigz/rigz` and `ghcr.io/igorlino/rigz/rigz-agents`, on a tag and by hand.
It leaves a version that the registry has, so a change in a folder of `features/src` needs a new `version` in its `devcontainer-feature.json`.

## Modules

- A command exists when a manifest names it and `<command>.sh` is beside the manifest.
  Nobody registers a module: `rigz` reads `modules/*/module.json`.
- A script finds every other file through `RIGZ_ROOT` and `RIGZ_LIB`.
  It never reads `BASH_SOURCE`; a test fails on that.
- A file with a shebang line is executable in git, and no other file is.
  The binary sets the modes by the same rule when it unpacks, and a test compares the two.
- No file in `modules/`, `lib/` or `bootstrap/` has a name that starts with `.` or `_`: Go would leave it out of the binary.
- A module that sources or starts a file of another module names that module in `requires` or `uses`.

## Checks

Run `just ci` before you report a change as done.
It runs the format check, the Markdown lint, ShellCheck, the idiom lint, `go vet`, the Go tests, the build, the shell tests, the pin check and the name check.

## Rules

- This repository will be public.
  No file names a company, a private host, an account, a vault or a person's address.
  `just names-check` fails on a host or an address that is not on a list in `scripts/`, and on a pattern of the local file `.private-names`.
  Add a host to `scripts/allowed-hosts.txt` only when it is public.
- Code that comes from a private repository is ported, not copied: replace each private value with a setting or an extension point, then run `just names-check`.
- An exit code comes from `internal/exit`, never from a literal number.
  In a script: `2` for a wrong argument, `3` when a person must act, `4` when the state does not allow the change, `5` when a restart is needed.
- A flag does not give a reserved letter or name another meaning: `-h, --help`, `-n, --dry-run`, `-j, --json`, `-y, --yes`, `-q, --quiet`, `-v, --verbose`, `-c, --check`.
  A test of `internal/registry` fails on one that does.
- No script calls `sudo`, and no script runs as root.
  Pass the one command that needs root to `run_elevated`, and give a command of the module the tag `needs-sudo`; the idiom lint fails on a call of `sudo`.
- No script downloads a file that it runs, unpacks or installs.
  Pin the file in `data/downloads.json` of the module: a version, and an address and a `sha256` for each system and architecture, or one for all under `any`.
  Take the checked file from `fetch_pinned <id>` (`lib/engine.sh`), which calls `rigz pkg fetch`; the idiom lint fails on a download piped into a shell or `tar`.
  A bootstrap script runs before `rigz` is there, so it repeats the pin and checks the hash itself; a test fails when the two pins differ.
- The `apps` group is run by the binary (`cmd/rigz/apps.go`, `internal/apps`): the catalog, its checks, the selection, the answer of `-j`, the block of the Brewfile and the exit codes.
  `modules/apps/lib/backend.sh` drives the package managers for the apps that the binary names, and reads the catalog only as the rows that the binary passes; no script reads the catalog with `jq`.
  A new field of the catalog goes into `internal/apps` first, with its check; an unknown field fails the load.
  An app from a disk image or a `.deb` carries its pin in `download`, and the backend takes the file from `fetch_pinned <key>`.
- A module is not always below `RIGZ_ROOT`: a module of an overlay is in the folder of its overlay.
  A script reads its own files through `RIGZ_MODULE_DIR` and `RIGZ_DATA_DIR`, and the folder of another module through `module_dir <id>` (`lib/engine.sh`), never through `$RIGZ_ROOT/modules/<id>`.
  In Go, a module has its folder in `module.Module.Dir` and a command in `registry.Command.Dir`; never join the root and the id.
- An extension point has a fixed id (`module.Points`, and the same list in `schema/module.schema.json`).
  A script of the core that reaches one calls `extension_source <point>` (one owner) or loops over `extension_files <point>` (many owners), and does what `rigz` itself does when no module claims the point.
  The functions that the file of a point must define are in the header of the script that calls it.
  A point is added when a real overlay needs it, never for a guess; the names, hosts and tools of a company are never in a contract, a test or an example.
- No file holds a private name, also not split into parts or encoded: `scripts/check-names.sh` reads the names from the local file `.private-names`, and a list of them in a test would publish them.
- The overlay code (`internal/overlay`, `cmd/rigz/overlay.go`) never registers an overlay without a person at a terminal: `add` and a new approval in `update` take no `--yes`.
  A test writes `overlays.json` itself, with `"dev": true`.
- A shell test that runs a command of the binary sources `tests/shell/rigz-bin.sh`, which finds or builds the binary and keeps the state of `rigz` in the folder of the test.
  A test that needs a download puts its file into the cache of `rigz` under its `sha256`; no test downloads.
- A hook ends with a result (`hook_exit`, `hook_run`, or `report_hook_result` after a long run) and changes only what its module owns.
  "Hook contract" in the design is the rule; `tests/shell/run-hook.sh` runs the hooks in a shell test, with a temp `HOME`.
- A GitHub action is pinned by its commit, with the version in a comment.
- Markdown has one sentence per line.
- A shell script passes ShellCheck with no finding, notes included; `.shellcheckrc` holds the policy.
- A script never calls `uname`: it asks `platform_os`, `platform_is_macos`, `platform_is_wsl` or `platform_arch`.
  A test fails on any other call.
- An entry script asks for `RIGZ_LIB` and sources `require-bash.sh` from it, right after `set -euo pipefail`.
  `lib/platform.sh` and the bootstrap must run on bash 3.2.
- A merged script must work on macOS and on Linux.
  Prefer one portable call (`sed -i.bak` and a delete) over a branch; branch on the platform functions when the systems differ.
