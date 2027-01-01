# rigz design

`rigz` is one public CLI, with modules, that sets up, checks and repairs a developer machine on macOS, Linux and WSL2.
It grew from an older tool, `tz`, that had one repository for each system.

This page is the design: the architecture, the contract of a module, how overlays are layered, and the decisions behind them.
It is for a person who changes `rigz`.
Most of it is built; "State of the implementation" lists what differs and what is not built, so a sentence here can describe a command that does not exist yet.

What `rigz` does today is on the pages for users, and each of these facts has its home there:

| Fact | Page |
| --- | --- |
| How to install, verify, update and remove | [installation.md](installation.md) |
| The commands of the binary, the reserved flags, the exit codes, the JSON | [commands.md](commands.md) |
| The folders, the local file, the shell block, the environment variables | [configuration.md](configuration.md) |
| The boundaries, root, downloads, the trust of an overlay, secrets, updates of what `rigz` depends on | [security.md](security.md) |
| What an overlay can change, and how to write one | [overlays.md](overlays.md) |
| The contract for an agent, and the skills | [for-agents.md](for-agents.md) |
| The migration from the old tool | [migrate.md](migrate.md) |
| The comparison with other tools | [why.md](why.md) |

[writing-docs.md](writing-docs.md) says which page owns which fact.

## Goals

- One code base for macOS, Linux and WSL2.
- Modules that a developer can add, skip or replace without a fork.
- Private data and private modules that stay outside the public repository.
- A first run that asks no question, saves the steps that need a person, and has a CI run that proves it on each system.
- Output and exit codes that an agent can rely on.

## Non-goals

- Native Windows without WSL.
- A generic configuration management system.
- A plugin registry or a versioned plugin API.
- Replacing `just` for people who work on the repository.

## Prior art

[why.md](why.md) compares `rigz` with the tools that set up a machine: mise, chezmoi, Nix, WinGet Configuration and DSC, Ansible, Jarvy and isetup.
None of them covers the imperative half: agent launchers with sandboxing, security audits, isolated git with 1Password signing, skill evaluation, and a health check that repairs.
That half is the reason to build.
mise was also looked at as a dependency for the declarative half, and left out.

The module concept was also compared with the extension systems of about 30 tools, in three groups: machine setup tools, plugin systems of command-line tools, and shell and editor extension systems.
The shape held: a folder by convention, one schema, core first, a fault that disables one module.
Fourteen rules came from that review, and each names its precedent where it stands:

- Approval of an overlay is bound to its content (Task, aqua, Terraform, pnpm).
- A hook reports through a file, not through its output (GitHub Actions).
- A hook declares that it supports a dry run (Ansible, dotbot).
- Shell code is one guarded file per module (Starship, antidote).
- A module can stand in for another through `provides` (the cost shows in Nix).
- The smaller rules are the cycle check, the time limit, the order of `uninstall`, the version that is read first, downloads per architecture, the idempotency test, unique shell and skill names, the rename path and the ownership of packages.

A registry, signatures, version ranges between modules, lazy activation and a declarative action language were looked at and left out: the audience is small and the modules are bash on purpose.

## Architecture

```text
rigz <group> <cmd>
  |
  +-- own subcommands: pkg, step, module, overlay, config, shell, todo,
  |                    migrate, setup, doctor, update
  |
  +-- everything else: justz (help, bare names, completion)
                         |
                         just, with generated group files
                           |
                           generated and module recipes -> scripts
```

- `rigz` is a Go binary, separate from `justz`.
- `rigz <group> <cmd>` is the one entry.
  Shims and bare names resolve to it.
- `rigz pkg` is the package engine, and `rigz step` runs one command through the run engine, with elevation when the module declares it.
- `just` and `justz` run behind it.
  A command runs a script by default, or a recipe when the module supplies one, so the runner can change later without a change for users.
- `rigz` writes one merged `commands.json` and one generated justfile per group, then hands help, bare command names and completion to `justz`.
- `tz` stays as the old name on a migrated machine: a shim of `justz` on files that `rigz` writes, as the command name of an overlay is.
  Without `justz` it is a plain script that runs `rigz`.

### What is written in Go

| Part | Reason |
| --- | --- |
| Catalogs: apps, tiers, retired apps, extensions, pins | JSON in, plan out; the largest drift and the most `jq` |
| Package providers: brew, cask, mas, gh-dmg, apt, deb, winget | One typed interface for three package targets |
| Elevation and Windows interop | One place for the sudo, gsudo, stdin and exit-code rules |
| Run engine: steps, failures with a re-run command, summary | Structured output from one place |
| Config layering and the module loader | Needs validation and clear errors |

### What stays in bash

- Tools that mostly call another CLI.
- The bootstrap, which runs on stock bash 3.2 before anything is installed.
- The sandbox and launcher glue, until there is a reason to port it.

The existing Go project `justz` is the template for the repository: CI matrix, goreleaser, build provenance, an install check in clean containers, a pin check and Renovate.

## Distribution and first run

[installation.md](installation.md) has the commands.
The rules behind them:

- Homebrew installs the binary on macOS and inside WSL2, from the same tap as `justz`.
  The formula depends on `just`, `justz` and bash 5.
- The core modules are embedded in the binary.
  The first run of a new version unpacks them to a versioned folder in the state directory, and `RIGZ_ROOT` points there.
  The binary and the core modules cannot differ in version.
- The unpacked files are copies in a folder the user can write to, and some run with sudo.
  Before a run, `rigz` compares the files it is about to run with the hashes in the binary; a changed file is kept as a copy, restored and reported.
- A developer who works on `rigz` sets `RIGZ_ROOT` to a checkout.
- Overlays stay on disk, outside the binary.

| Target | First run |
| --- | --- |
| macOS | A bootstrap script on stock bash 3.2 installs Homebrew (and first the Xcode command line tools), then `brew install` of the formula, then `rigz setup` |
| WSL2 | A PowerShell script on Windows enables WSL, installs the distribution, resumes after the restart and writes `.wslconfig`; inside the distribution the same bootstrap script installs Homebrew, then the formula, then `rigz setup` |

- Both bootstrap scripts are release assets, and `rigz` can print them.
- No step needs a checkout of the repository.
- Homebrew refuses a formula from a tap it does not trust.
  Every install hint includes the step that trusts this one formula.

### Updating rigz itself

- `rigz update` upgrades `rigz` through Homebrew first, then starts itself again under the new version.
- A new version unpacks its modules to a new folder and writes the generated files again.
  The folder of the old version is removed after the first run that succeeds.
- `rigz --version` prints the version of the binary; `rigz module list -j` shows the commit of each overlay.
- `rigz update` does not move an overlay.
  `rigz overlay update <name>` shows the new commits, the changed files and what the overlay newly brings, and asks before it loads them; see "Overlays" in [security.md](security.md).
- Each release has a changelog.

## Modules

A module is a unit that installs and retires together.
It is coarser than a feature id: about 20 to 25 modules for 47 features.

```text
lib/                      common, platform, op-helpers, report, sudo, pkgdiff
modules/
  apps/                   module.json, apps.sh, hooks/, lib/, data/, tests/
  sbx/
  ai-launchers/
  ai-mcp/  ai-skills/  skill-eval/
  sec-audit/  sec-fleet/  sec-distrust/
  tool-git/  tool-op/  tool-vscode/  tool-chrome/
  tool-wsl/  tool-macos/
```

- `module.json` is a fragment of the `justz` command registry, plus `requires`, `provides`, `extends`, `shims`, `retired`, `formerIds`, `deprecated`, `dryRun`, `timeout` and the feature entries.
  One schema, `schema/module.schema.json`, extends the registry schema; there is no second format.
  `rigz` leaves its own fields out of the merged `commands.json`.
- `retired` lists what the module itself no longer installs, such as an old shim or tool.
  The list of retired apps is data of the `apps` module.
- Hooks, shell code, data and skills are found by their place in the folder; see "File conventions".
- `requires` can name a minimum version of `rigz`.
  An older binary disables the module and states the reason.
  `rigz` reads this version before it checks the rest of the manifest, so a manifest with a field that the binary does not know gives the version as the reason, not a schema fault.
- `provides` lists the ids that the module can stand in for.
  `requires` and `uses` resolve against the ids and the `provides` of the enabled modules.
  Without it, a module that replaces a core module would disable every module that requires the core id.
- `formerIds` lists the earlier ids of a renamed module.
  A local file, a profile or a `requires` that names a former id still resolves, and `rigz doctor` prints the new id.
- A module that the core drops stays for two minor releases as a manifest with `deprecated` and its `uninstall` hook.
  The modules are embedded, so without this an upgrade would take away the only way to remove what the module installed.
  `rigz doctor` reports a deprecated module with the release that removes it.
- A command and a shim can each carry their own `requires`; see "Needs of one command".
- `os` takes the words of `just`: `macos`, `linux`.
  It cannot say that a Windows host is needed, so a manifest has a `host` field for that, with the words `windows` and `desktop`.
  A module for WSL2 declares `os` `linux` and `host` `windows`; a module for apps with a window declares `host` `desktop`.
- A module and a command can each carry `os`.
  Every command carries the safety tags of the registry (`destructive`, `asks-first`, `needs-sudo`, `needs-terminal`, `long-running`, `read-only`, `idempotent`), plus `needs-restart`.
  The registry takes any word as a tag, so the new one needs no change in `justz`.
- Features stay as entries inside the manifest of their module.
- Scripts find shared code through `RIGZ_ROOT` and `RIGZ_LIB`, which the binary exports.
  A script never computes a path from its own location.

### How independent a module is

Modules are independent at three strengths.

| Strength | Examples | What it means |
| --- | --- | --- |
| Independent | `tool-eza`, `tool-zoxide`, `tool-wsl`, `tool-macos`, `tool-phone` | One script, own check, own tests; deleting the folder affects nothing else |
| Independent with declared needs | `ai-mcp` needs `ai-skills`; the microVM tier of `ai-launchers` needs `sbx` | Works through `requires` and `uses`; a missing need disables the module, one command or one path, with a stated reason |
| Coupled by design | Every module | See the four couplings below |

The four couplings that every module accepts:

- **Shared library.**
  `lib/` is an API; a change there reaches every module that sources it.
- **Shared data.**
  A module declares the packages it needs and the package engine installs them.
- **Shared group names.**
  Several modules put commands in one group, and no module owns a group.
- **Extension points.**
  A module changes core behaviour only where the core names a point.

A module cannot add a package source, an extension point or a new kind of hook.
Those live in the Go engine and need a core change.

### Needs of one command

A need can belong to a module, to one command, to one shim, or to one path inside a command.

| Field | Where | When the need is missing |
| --- | --- | --- |
| `requires` | Module | The module is disabled |
| `requires` | Command | That command is disabled; the rest of the module works |
| `requires` | Shim | That shim is not written |
| `uses` | Command | The command runs; the path that needs the module exits `4` and names the command that enables it |

- Each field takes module ids; what a command needs of the machine is in its `host`, and a command that lacks it ends with `4`.
  Only the module level takes a minimum version of `rigz`.
- A command inherits the `requires` of its module.
- `uses` is for a need that depends on a flag.
  A module also runs after the modules it uses, where the order is free: the skills install with the `npx` that the module of Node.js brings.
  The script asks the library with `require_module <id>` at the point of use; the library prints the reason and exits `4`.
- The launchers are the case: `rigz ai <agent>` declares `uses` `sbx` for its microVM tier, and each `sbx-<agent>` shim declares `requires` `sbx`.
  A machine without Docker keeps the `s-*` launchers.
- Hooks follow the module level only.
  A hook must work when a need of one command is missing, and the `check` hook reports that command as disabled with its reason.
- The order of hooks comes from the module level only.

### Rules that keep modules independent

CI checks each one.

| Rule | Check |
| --- | --- |
| A module sources only `lib/` and the modules in its `requires` | A lint fails on any other path |
| A script reaches a module named only in a command's `requires` or `uses` from that command alone | The same lint, per entry script |
| A call of `require_module` names a module in the `uses` of the command | The same lint |
| A module runs a command of another module only as `rigz <group> <cmd>`, and only for a module in its `requires` or `uses` | The same lint fails on a script path of another module |
| `lib/` never calls a module | The same lint |
| The tree works without any one module | For each module, generate without it and run `rigz module check`; the full tests run once. A module that others only `uses` must leave their commands enabled |
| The core has no hidden privilege | Every core module also works from an overlay folder |
| Command names in a group, shim names and `provides` ids are unique among enabled modules | A collision fails the build and names both modules; at load the later module is disabled |
| A shell name is unique among modules | `rigz module check` reads the functions, aliases and completions that each `shell/init.zsh` defines; a collision fails like a command collision |
| A hook is safe to run twice | CI runs `install` twice; the second run must report `ok` |

Some commands call another module.
The security audit runs the VS Code tool and the MCP tool runs the skills tool, so both have `requires`; the launchers run the sandbox on one path only, so they have `uses`.

### Hook contract

`setup`, `doctor`, `update` and `module remove` call each enabled module through the same five hooks.

| Hook | Called by | Meaning |
| --- | --- | --- |
| `check` | `rigz doctor` | Report state; change nothing |
| `install` | `rigz setup`, `rigz doctor --fix` | Bring the module to a working state |
| `configure` | `rigz setup`, `rigz doctor --fix` | Per-user configuration after install |
| `update` | `rigz update` | Upgrade what the module owns; remove its `retired` items |
| `uninstall` | `rigz module remove` | Remove what the module installed and configured |

Today these are hard-coded lines in three long scripts, with flags that differ per tool (`--check`, `--status`, `check`, `-t`).

- **Order.**
  Modules run in the order of `requires`, then by id.
  `uninstall` runs in the reverse order.
  A cycle in `requires` is a fault at load that names the loop.
- **Environment.**
  The engine sets `RIGZ_MODULE_ID`, `RIGZ_MODULE_SOURCE`, `RIGZ_MODULE_DIR`, `RIGZ_HOOK`, `RIGZ_DATA_DIR`, `RIGZ_STATE_DIR` and `RIGZ_RESULT` for a hook, next to `RIGZ_ROOT` and `RIGZ_LIB`.
  `RIGZ_DATA_DIR` holds the data of the module after the overlays and the local file changed it.
  `RIGZ_STATE_DIR` is a folder of this module alone; the engine deletes it after `uninstall`.
  An entry script of a command gets the same variables, except `RIGZ_HOOK` and `RIGZ_RESULT`.
- **Failure.**
  A failed hook is recorded with its re-run command, the modules that require it are skipped with that reason, and the run continues.
- **Result.**
  A hook reports one of `ok`, `changed`, `failed`, `needs-person` or `needs-restart`, with a message and a fix command.
  It reports through one library call, which writes JSON with a `schema` version to the file that `RIGZ_RESULT` names.
  What a hook prints is a log and is never read as a result.
  Without a report, the exit code decides: `0` is `ok`, `3` is `needs-person`, `5` is `needs-restart`, and any other code is `failed`.
  A hook that `set -e` ends before it reports is `failed` with the file, the line and the command that stopped it: `lib/engine.sh` sets a trap for it, so a hook sources that file first.
  The command is the text of the script, never the value of a variable.
  Of a pipeline only the line is named, because bash does not say which part failed.
  The run engine prints the result for people and as JSON.
  The engine cleans what a hook reported before either: a control character, an escape sequence or a character that reorders text becomes `�`, and each text is one row, because a hook of an overlay is not code of `rigz`.
  A fix is one command line that a person can copy; `rigz` prints it on a row of its own, below `run:`.
  A fix with a comma and a space outside quotes is a sentence, and `rigz` prints it as advice, after `do:`.
  The fix that a hook of an overlay wrote names the overlay and has no color.
  A hook marks a command inside a message or a detail: `declined (run: {{run: rigz update apps}})`.
  `rigz` takes the mark off, in the JSON too, and gives the command its color, except in the text of an overlay.
  Text without the mark gets no color: `rigz` does not guess what is a command.
  `hook_say` prints a line of the log with the same marks and the same looks.
  A marked command has no `}}` in it, because the mark ends there.
  The output of a check is shown for a failure and with `-v`; for a step that waits for a person or a restart, `rigz doctor` names the command that shows it.
- **Time limit.**
  A `check` hook has a limit of 30 seconds, so that one hook that hangs cannot block `rigz doctor`.
  The other hooks have no limit, because an install can take long.
  The `timeout` field of the manifest sets a limit per hook.
  A hook that passes its limit is stopped and recorded as `failed` with its re-run command.
- **Exit code of a run.**
  `1` when a hook failed; else `3` when a step waits for a person; else `5` when a restart is needed; else `0`.
- **Disable and remove.**
  `rigz module disable` stops loading a module and changes nothing that is installed.
  `rigz module remove` runs the `uninstall` hook, then disables the module.
  When an enabled module requires the one to remove, `rigz module remove` exits `4` and lists those modules.
  `rigz module disable` lists them and asks, because it disables them too.
  When the `uninstall` hook fails, the module stays enabled and the failure is recorded.
- **Repair.**
  `rigz doctor --fix` runs `install` and `configure` for each module whose `check` failed.
  There is no separate repair hook.
- **Dry run.**
  `--dry-run` on `setup`, `update` and `module remove` sets `RIGZ_DRY_RUN`; a hook then prints what it would do and changes nothing.
  That is a promise of each script, so the manifest lists in `dryRun` the hooks that keep it.
  Under `--dry-run` the engine runs only those hooks and reports each other one as "would run, no dry run".
  The engine itself elevates nothing and changes no package under `--dry-run`.
  A dry run is an estimate: a later step can depend on a change that an earlier step did not make.
- **Root.**
  The manifest lists in `sudoHooks` the hooks that can run a command as root, and a run asks for the password before its first hook only when it has one of them.
  Without the key, that is every hook of a module that has a command with the tag `needs-sudo`.
- **Twice.**
  A hook is safe to run again.
  `rigz doctor --fix` and a second `rigz setup` depend on it, and CI tests it.
- **Packages.**
  The package engine records which modules asked for each package, and whether the package was there before `rigz`.
  `uninstall` gives up the request of the module.
  The engine removes a package only when no module asks for it and `rigz` installed it.
- **Work that is not an upgrade.**
  The old update run also builds the sandbox image and refreshes the certificate distrust.
  Each becomes the `update` hook of its own module.

### Writing a module

- `rigz module new <id>` writes a folder with a manifest, one script, one `check` hook and one test.
- `rigz module check <path>` runs the checks of "Validation" on one module, in a checkout or in an overlay.
  A lint whose program is missing is left out by name; `--strict` makes that a fault.
- `rigz module test <path>` runs the tests of a module of an overlay, or of every module of one.
  Each test gets a temporary home folder whose configuration has the overlay in use, as `rigz overlay add --dev` leaves it, and `rigz` on the `PATH`.
  It registers nothing and asks nothing: the tests are code of the folder, and the person who starts them runs them as they would with `bash`.
  The tests of `rigz` itself run with `just sh-test`.
- A module documents each command in the `detail` field and can add a `README.md`.
  A drift test fails when a document names an unknown command or an undeclared flag, or double-quotes free text in an example.

### Validation

A module is validated at three moments.

| Moment | Covers | Cost |
| --- | --- | --- |
| Load, on every run | The manifest of every module | Small; no script is read |
| `rigz module check <path>` | One module, in a checkout or an overlay: manifest, scripts, data, documents | Seconds |
| CI | The core as a whole | Minutes |

At load:

- The minimum version of `rigz` is read first; a binary that is too old stops here with that reason.
- The manifest parses and matches `schema/module.schema.json`.
  A top-level key that the schema does not know is a warning at load, and a fault in `rigz module check` and in CI.
- The id matches its pattern and is unique.
- Every path is relative and has no `..`.
- `os`, `requires`, `uses`, `extends` and the minimum version of `rigz` resolve, and `requires` has no cycle.
- Command names in a group, shim names and `provides` ids are unique among enabled modules.
- An extension point that takes one owner has one.
- An overlay is registered and matches what was approved, and the core files match the hashes in the binary.

`rigz module check` adds:

- The source lint: a script reaches only `lib/` and the modules in `requires` or `uses`, and `require_module` names a module in `uses`.
- The script rules: executable bit, header, no `uname`, no `sudo`, no edit of a startup file, no download piped into a shell.
  For a module of an overlay the last four are patterns of one line, without its tests; `# idiom-ok: <rule>` at the end of a line allows one justified case.
  For the modules of `rigz` its own tests hold them, with the cases that `rigz` allows by name.
- ShellCheck and the idiom lint.
- Reserved flags keep their meaning.
- Every download entry has a version, and an address and a `sha256` for each system and architecture that the module declares.
- `shell/init.zsh` passes `zsh -n`.
  Its names collide with no other module, and a name that is private to the module starts with `_rigz_<id>_`.
- A skill has the name of its folder, and the name is unique among the modules and the external skills.
- The drift test of the documents.
- The manifest matches the files.
  Every command has an entry script or a recipe.
  Every declared flag appears in the script.
  Every file in `hooks/` has the name of a hook.
  Every shim runs a command that exists.

CI adds:

- The removal test of each module.
- The idempotency test: `install` runs twice, and the second run reports `ok`.
- Every core module also works from an overlay folder.
- The tests on each system that a module declares.
- Every command belongs to a feature entry.

When validation fails at load:

- The module is disabled with the reason, and every other module keeps working.
  One broken overlay does not stop `rigz`.
- A call of one of its commands exits `2` and prints the reason.
- `rigz doctor` and `rigz module list` report it.
- When two modules have the same id, the same command name in a group, the same shim name, the same `provides` id or the same single-owner extension point, the one loaded later is disabled, never both.
  The core loads first, then the overlays in the order of their registration, so an overlay cannot take the place of a core module this way.
- The whole module is disabled, not the one command: a module with a part missing is harder to reason about.
  The cost is that a core release with a new command name can disable an overlay module.
  `rigz doctor` puts such a module first in its report, and the changelog names every new command.
- In CI the same faults fail the build.

### Rules for the generated justfiles

Tested on just 1.59.0.

- `import?` adds overlay commands to an existing group; `mod?` adds a new group; a missing optional file is skipped.
- Module paths must be string literals, so overlays live in a fixed place and `rigz` writes the paths.
- A `set` line in an imported file is an error.
  Settings live only in the generated group file.
- A recipe runs in the directory of the generated file.
  A recipe addresses its script with `source_directory()`.
- An overlay never redefines a recipe of an enabled module.
  That would need `allow-duplicate-recipes`, and the import order would decide which one runs.
- `rigz` pins a minimum `just` version and compares `just` releases on fixtures before raising it.

## File conventions

### Repository

```text
embed.go            embeds modules/ and lib/
cmd/rigz/           the main package
internal/           the engine
modules/            core modules
lib/                shared shell library, test harness, lint patterns
schema/             module.schema.json
bootstrap/          bootstrap.sh, bootstrap.ps1
skills/rigz-cli/    the CLI skill
skills/rigz-overlay-authoring/   the skill for authors of an overlay
evals/              scenarios for the skill
tests/              cases that span modules
docs/
```

- Go cannot embed a file from a parent folder, so `embed.go` is at the root.
- Go skips a file whose name starts with `.` or `_`.
  No file in `modules/` or `lib/` has such a name.
- `.gitattributes` sets `* text=auto eol=lf`.
  A checkout on Windows must not give a shell script other line endings.
- The root also holds `README.md`, `AGENTS.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md` and `LICENSE`.

### Module folder

```text
modules/<id>/
  module.json         required
  <cmd>.sh            entry script, one per command
  <cmd>.<os>.sh       part for one system, sourced by the entry script
  recipes.just        optional
  hooks/<hook>.sh     check, install, configure, update, uninstall
  lib/                sourced helpers; another module sources them only through requires
  data/               JSON that the module owns
  assets/             files that are not shell: images, filters, templates
  shell/init.zsh      shell code for rigz shell init
  skills/<name>/      skills that the module ships
  tests/test-*.sh     with tests/fixtures/
  README.md           optional
```

An overlay module has the same shape.

### Names

- A module id matches `^[a-z][a-z0-9-]*$` and is unique across the core and all overlays.
  A second module with the same id is a fault that names both folders; see "Validation".
- The group of a command comes from the manifest, not from the id.
- File names are lower case with hyphens.
  The exceptions are names that a tool fixes: `SKILL.md`, `README.md`, `Dockerfile`, `Brewfile`.
- An entry script has the name of its command.
- `<os>` in a file name is `macos` or `linux`, the same words as the `os` field.
- A shell function or variable that is private to a module starts with `_rigz_<id>_`.
- A skill has the name of its folder.

### Scripts

- An entry script has a shebang and the executable bit.
  A sourced file has neither, and starts with `# shellcheck shell=bash`.
  Today 36 scripts are executable and 35 are not, with entry scripts on both sides.
- Embedding drops file modes.
  The unpack step sets the executable bit by this rule, and a lint checks the rule in the repository.
- Every entry script starts the same way:

```bash
#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
source "$RIGZ_LIB/common.sh"
```

- `rigz` runs a script with the bash 5 that it found.
  A script computes no path from its own place.
- A script asks the platform library which system it is on.
  A lint fails on a call of `uname` outside `lib/`.
- When the logic of two systems differs by a few lines, the script branches.
  When it differs more, the entry script sources `<cmd>.<os>.sh`; the command and its flags stay the same on both systems.

### Manifest and data

- Every path in a manifest is relative to the folder of the module.
  A path that is absolute or contains `..` fails validation.
- A manifest names its schema in a `$schema` key, and `rigz fmt` sorts it.
- JSON has no comments.
  A note for a reader goes in a `detail` or `note` field.
- A hook is the file `hooks/<hook>.sh`; the manifest does not list hooks.
  It names a hook only to state a property: `dryRun`, `sudoHooks` and `timeout`.
- Script is the default for a command.
  `recipes.just` exists only when a command needs a real recipe, and `rigz` writes the `[doc]` line from the manifest.
- An overlay changes a data list of a module with a module of its own: that module names the owner of the list in `uses` and has a file of the same name in its `data/`.
  The file is `{"entries": [...], "skip": [...]}`: an entry with the key of an entry of the list takes its place, any other entry is added, and `skip` leaves entries out.
  The owner states the key of each list in `lists` of its manifest; a Brewfile is text, and the plain lines of the overlay are added at its end.
  A list can name a second field in `keyOr`, which names an entry that lacks the first: an external skill has its `name` as the key, and an entry without a name stands for every skill of its repository, with the `repo` as the key.
  Such a key is names with `/` between them, so the two kinds of key never meet.
  Of two overlays that bring the same key, the first keeps it.
  A key to leave out that the list does not have is a line and no fault, because a later version of the list can drop it.
  An entry of `rigz` that changes under the entry of an overlay is named on each run, until the author changes or removes theirs.
- A feature entry loses `paths`, `sync` and `targetOS`.
  The folder and the `os` field say the same.

### Tests

- One harness in `lib/test.sh` gives the pass, fail and skip functions.
  Today 7 test files define their own.
- A test file is `tests/test-<topic>.sh`; `tests/test-<topic>.<os>.sh` runs on that system only.
- Fixtures and stubs are in `tests/fixtures/`.
- A case that needs more than one module is in the top-level `tests/`.
  Two of the old test files span 4 to 7 groups and are split or moved there.
- Go tests are beside their package, with data in `testdata/`.

### Skills

- `skills/rigz-cli/` at the root is the skill for the CLI; `npx skills add` and the marketplace entry read it there.
- `skills/rigz-overlay-authoring/` at the root is the skill for the authors of an overlay.
- A skill that belongs to one module is in that module.
- Installed skills share one folder, so `rigz` records the module that owns each one.
  The `uninstall` hook removes only the skills of its module.

## Discovery

`rigz` finds modules on each run; nobody registers a core module by hand.

1. It reads `modules/*/module.json` in the core.
2. It reads `modules/*/module.json` in each registered overlay.
3. It enables a module when its `os` matches the platform, config does not skip it, its `host` is there, and its `requires` resolve.
   Inside an enabled module it then disables each command and shim whose own `requires` do not resolve.
4. It hashes the manifests.
   When the hash changes, it rewrites the merged `commands.json`, the group justfiles and the shell files in a state folder.
   It holds a lock and replaces each file in one step, so two runs at the same time are safe.

There is no rebuild command.

### What a new module folder gets

| Where | What appears |
| --- | --- |
| `rigz`, `rigz help`, `rigz <group>` | Its commands, on the systems its `os` names |
| Bare names and shell completion | Its commands |
| `rigz doctor`, `rigz setup`, `rigz update` | Its hooks |
| `just check` and CI | Its tests, on each system it declares |
| `rigz help -j` | Its commands with `os`, safety tags, exits and detail |
| `rigz module list -j` | Id, source (core or overlay name), enabled state, the reason when disabled, `os`, `requires`, and each command with its own state, reason, `requires` and `uses` |

### What is not automatic

- **Trust.**
  Finding a module means running its code with the rights of the user.
  Core modules are found by scan.
  An overlay is loaded only after `rigz overlay add` registered it; a folder that appears in the overlays directory without that is reported, not loaded.
  An overlay from git is pinned to a commit, and a change of its content needs a new approval.
- **Steps that need a person.**
  A module whose install needs a sign-in is found and listed, carries `needs-terminal`, and exits `3`.
  The step is saved, and `rigz todo` lists each saved step with the command to run.

### Limits

- `just` cannot glob, so every dynamic part lives in the generated files.
  A fault in the generator reaches every command; it has its own tests and fixtures.
- Group labels and descriptions belong to the core.
  An overlay adds a group with its own label; it does not relabel a core group.
- The module list differs per machine.
  A bug report includes the output of `rigz module list -j --redact`.

## Shell surface

A tool like this is used daily through names on `PATH` and a block in `~/.zshrc`, not only through `rigz <group> <cmd>`.

| Item | Owner | Rule |
| --- | --- | --- |
| The `tz` alias, the short help command | Core | Shims from `justz`, written by `rigz setup`; `rigz` itself is the binary from Homebrew |
| `s-<agent>`, `sbx-<agent>` | `ai-launchers` | Each shim runs `rigz ai <agent>` with a tier; none holds a script path |
| `op`, `open`, `xdg-open`, `code` on WSL2 | `tool-wsl` | Declared in the `shims` field of the manifest, written by the `configure` hook |
| Functions, aliases, completion, tool init lines | The module that needs them | The file `shell/init.zsh` of the module |
| The block in the startup file | Core | One marked block with one line: `eval "$(rigz shell init zsh)"` |

- `rigz shell init` gives the shell the code of every enabled module.
  No path is stored in a startup file, so an upgrade or a rename cannot leave a stale one.
- The code is not printed as one text: a syntax error in one module would then stop all of it, in every new shell.
  `rigz` writes one file per module to the state folder when the manifests change, and `rigz shell init` prints one guarded `source` line per file.
  A module whose file fails `zsh -n` gets no line, and `rigz doctor` reports it with the reason.
- `rigz shell init --time` prints the start time of each module.
  `RIGZ_SHELL_SKIP` takes module ids to leave out, for a shell that must start when a module is broken.
- bash gets the completion and nothing else: `rigz shell init bash` prints the lines that load the completion of `rigz` and of the command names of the overlays.
  The shell code of a module is code for zsh, the shell that `rigz` sets up.
  `rigz` writes no line to a startup file of bash; a person who works in bash adds `eval "$(rigz shell init bash)"`.
- No module edits a startup file itself; a lint fails on it.
- The `uninstall` hook of a module removes its shims; `rigz setup --uninstall` removes the block.
- A sandbox tier is named for what it gives, not for its mechanism.
  `s-*` is the sandbox of the agent itself; `sbx-*` is the microVM; `dc-*` is the dev container of the project, which gives the toolchain of the project and no boundary.
  "Agent sandboxes" in [security.md](security.md) has the limits of the first.

## State, configuration and environment

[configuration.md](configuration.md) names what is on a machine today.
The table and the rules below are the design, with the layers that are not built.

| Kind | Place | Holds |
| --- | --- | --- |
| Configuration | `~/.config/rigz/` | `config.json` (the local file), `overlays.json` (registered overlays and their pins), `overlays/`, environment and secret-reference files |
| State | `~/.local/state/rigz/` | Unpacked modules, generated files, the shell file and the state folder of each module, the record of who asked for each package, reports, the saved steps of `rigz todo`, kept copies of changed files |
| Cache | `~/.cache/rigz/` | Downloads and what can be built again |

- The XDG variables move these places.
- Every environment variable that `rigz` defines starts with `RIGZ_`.
  `rigz help -j` lists them through the `env` field of the registry.
- Files that differ per person (environment files, secret references) are in the configuration folder or in the `config/` of an overlay.
  The core holds none.
- A profile is a named set of module skips and tier choices, in `config/profiles/<name>.json` of the core or of an overlay.
  `rigz setup --profile <name>` selects one.
- When two overlays set the same field, the one registered later wins.
  `rigz overlay list` shows the order.
- `rigz config get <key>` prints the value and the layer that set it.
- `rigz module enable <id>` and `rigz module disable <id>` write the local file.

### Migration from the old tool

[migrate.md](migrate.md) says what `rigz migrate` does.
The rules behind it:

- The migration copies and keeps, and deletes nothing: a person can go back.
- The old tool (`tz`) has 27 `TZ_*` variables.
  An old variable is still read, with a warning that names the new one, because a startup file that still exports one must not change what a command does without a word.
  `internal/engine/oldenv.go` lists the names, and takes no new one.
- The `tz-cli` skill and the `rigz-cli` skill are never installed together.

## Command conventions

Every command follows the same exit codes and the same reserved flags, so a person or an agent learns them once.
[commands.md](commands.md) is the contract: the exit codes, the reserved flags, the JSON, a run without a terminal, and a command that cannot run.
`internal/exit` holds the codes, and a test of `internal/registry` fails on a flag that gives a reserved letter or name another meaning.

What the design adds to that page:

- `justz resolve` uses `3` for "no match"; `rigz` turns that into `2`.
- Every JSON document carries a `schema` version.
  `doctor`, `setup` and `update` get JSON from the run engine, with no work in each script.
- A command tagged `destructive` or `asks-first` needs `--yes` when there is no terminal; without it the command exits `3` and changes nothing.
- A step that needs a person is saved for `rigz todo`.
- An unknown command gets the nearest names.

## Platform model

| Target | Package sources | Notes |
| --- | --- | --- |
| macOS | brew, cask, mas, gh-dmg | BSD tools; stock bash 3.2 at bootstrap |
| Linux (inside WSL2) | apt, deb, brew | GNU tools |
| Windows host (from WSL2) | winget, through gsudo | Called as `*.exe` with closed stdin |

The platform library answers three questions: `is_macos`, `is_wsl`, `has_windows_host`.
In a manifest the first two targets are `os` `macos` and `linux`; the third is `host` `windows`.
Plain Linux follows from the second target and is not a stated goal.

WSL2 has work that does not fit one run.
A change to `/etc/wsl.conf` or `.wslconfig` needs a restart of WSL, and the access rule on `/dev/kvm` is lost at each restart.
Such a step carries `needs-restart`, exits `5`, and is saved for `rigz todo`; the `check` hook reports it until it is in effect.

## Layers and overlays

| Layer | Visibility | Holds |
| --- | --- | --- |
| Core | Public | Modules, engine, a small recommended tier |
| Personal overlay | Private, one per developer | Apps, extensions, vault names, git identities |
| Corporate overlay | Private | Company modules and data |

- An overlay is a folder with the same shape as the core: `modules/<id>/`.
- Overlays live in `~/.config/rigz/overlays/<name>/`; `rigz overlay add` registers one.
- Config resolves in this order: core defaults, profile, overlay, local file.
- A module of an overlay adds entries to a data list of another module, skips inherited ones, or overrides fields.
  The lists are a base that every developer changes: the apps and the extensions of one person are never those of another.
- An overlay replaces a core module in one way: the local file of the user skips the core module, and the overlay supplies a module with its own id, the same command names, and the core id in `provides`.
  It never redefines a recipe of an enabled module.
- An overlay module can ship skills and MCP bundles as data, like a core module.
- `rigz overlay list`, `rigz overlay remove` and `rigz overlay update` manage registered overlays.
- `rigz overlay remove` first runs the `uninstall` hook of each module of the overlay, in reverse order.
  When one fails, the overlay stays registered; `--force` removes the registration and lists what was left behind.

### A command name of an overlay

A person who uses one overlay need not learn `rigz`.
An overlay names one command in `cli` of a module, such as `kit`; `rigz overlay add` shows the name for approval, because it is a new program on the `PATH`.
The name is a shim of `justz` on files that `rigz` writes for it in the state folder (`<state>/names/<name>`): a justfile, one file for each group, and one registry with the name as `cli`.
So its interface is that of `justz`: the help with the groups of the overlays first, the docs of one command, a bare command name, and a second name for the help (`kith`).
`kit --version` prints the version of `rigz`, through a private recipe that `justz` 0.14.0 or newer runs for it.
Every recipe starts `rigz`, which runs the approved copy of the overlay with the same checks, flags and exit codes; the commands of the binary itself (`overlay`, `module`, `help`) are there too.
`rigz` never takes a name of another program, and of two overlays that want one name the first keeps it.
`rigz overlay add`, `update` and `remove` write and remove the name, the configure hook of the core writes it again, and its check hook finds a name that is not in place.
`rigz help -j` names each such command, so that an agent knows that it and `rigz` are one program; the skill stays about `rigz`.
With zsh the name completes: `rigz` keeps the completion of `justz` in its state folder, and its startup block loads it.
bash has the same through `rigz shell init bash`.
The line below the heading of its help says what the name is: `rigz` with that overlay, the modules whose lists the overlay changes, and that `setup`, `update` and `doctor` work on the whole machine.
`rigz bootstrap -o <origin>` adds an overlay before `rigz setup`, so that a new machine is one line and one approval, and `rigz setup` installs `justz`.
An author takes the justfile for the work on an overlay from `templates/overlay/justfile`; it is not on the `PATH`.

### Extension points

A company overlay replaces behaviour in these places, so the core names each one:

- Extra steps in `setup`, `doctor` and `update`, through the hooks of an overlay module.
- The launch route of an agent (direct, or through a gateway).
- The sandbox kit.
- The repository host of the fleet scan.
- Private registry and credential files for Go and Node.

Each point that a module can claim has a fixed id, and a manifest names the points it uses in `extends`.

| Id | Point | Owners |
| --- | --- | --- |
| `ai.launch-route` | The launch route of an agent | One |
| `sbx.kit` | The sandbox kit | One |
| `sec.fleet-host` | The repository host of the fleet scan | One |
| `pkg.credentials` | Registry and credential files | Many |

Two enabled modules on a point with one owner are a fault at load that names both.
The extra steps need no id: they are the hooks of the overlay module.

### Catalog tiers

| Tier | Default | Rule |
| --- | --- | --- |
| Base | Always | What `rigz` itself needs |
| Recommended | On, skippable | Development tools on every platform, with no sign-in, licence or dialog |
| Optional | Off | In the core catalog; a module that needs one declares it |
| Overlay | Off | Personal or corporate |

A module declares what it needs; a tier only sets a default.
1Password and the agent CLIs are optional for that reason.

## Security

[security.md](security.md) states the boundaries and what `rigz` does today to keep each: root, the files that it runs, downloads, overlays, shell code, agent sandboxes, secrets, releases, the CI workflows and upstream updates.
It was checked against the code, sentence by sentence.

The design asks for more than is built.
Each line below is a rule of the design that the code does not keep yet; none of them is on a page for users.

| Area | Designed, not built |
| --- | --- |
| Files that `rigz` runs | The content of a generated file is compared with what the manifests produce: only a digest of the manifests is compared. A file that was added to the unpacked folder is found |
| Agent sandboxes | Every launcher adds the startup files, `~/.ssh`, the git configuration, the three folders of `rigz` and the shim folder to the write-deny list of its agent: the Seatbelt profile denies every write outside the folders that the launcher allows, the sandbox settings of Claude Code name five paths, and the other launchers pass no list. A launcher says at start what its agent enforces ([#13](https://github.com/igorlino/rigz/issues/13)) |
| Downloads | A global npm install names a version. An external skill is pinned to a commit. A catalog entry that removes the quarantine attribute states the reason. The image of the sandbox checks a hash of what it downloads ([#12](https://github.com/igorlino/rigz/issues/12)) |
| Overlays | `rigz module list` marks an overlay that was added with `--dev`: `rigz overlay list` does. `rigz overlay update` shows a difference of the files: it shows the commits and the parts that changed. A profile that skips a core module |
| Shell code | The output of `rigz shell init` names the module of each `source` line in a comment |
| Windows host | `winget.exe`, `gsudo.exe` and `powershell.exe` are found once and called by full path. An environment variable replaces one only in tests. No string is built into a PowerShell or `cmd.exe` command; one Go function passes the arguments: two scripts build a value into one ([#14](https://github.com/igorlino/rigz/issues/14)). The credential cache of gsudo is checked |
| Secrets | `--verbose` and saved reports hide the values of variables that the registry marks as secret. A test that every file with a credential has mode `0600`. `rigz module list -j --redact` |
| Agents | `rigz help -j` and `rigz doctor -j` give the source of each text and each command (core, or the name of an overlay), and the skill tells an agent to treat text from an overlay as data ([#10](https://github.com/igorlino/rigz/issues/10)). Safety tags in `rigz help -j` ([#11](https://github.com/igorlino/rigz/issues/11)). `rigz todo` ([#9](https://github.com/igorlino/rigz/issues/9)) |

## For agents

[for-agents.md](for-agents.md) is the contract for an agent.
The rules behind it:

- One skill for the use of `rigz`, `rigz-cli`, hand-written and committed in this repository, with references.
- One optional skill for the authors of an overlay, `rigz-overlay-authoring`.
  It is a skill of its own because the request differs (write an overlay, not run a command) and because few people need it; a person installs it by name.
- The skill teaches judgment: the discovery workflow, which sandbox tier to choose, which steps need a person, how to quote free text.
- Facts come from `rigz help -j` at run time, so platform filtering and overlay commands need no change to the skill.
  `rigz help -j <group>` and `rigz help -j <group> <cmd>` limit the output to what the agent needs.
- Judgment about one command goes in the `detail` field of the registry.
- Exit codes, reserved flags and JSON follow "Command conventions"; an agent learns them once.
- The safety tags are enforced, not only printed: see "Without a terminal".
- `rigz doctor -j` gives a `fix` command for each finding, and `rigz todo -j` lists the steps that wait for a person.
- The sandbox image contains the binary, so an agent inside a sandbox has the same CLI.
  A command that needs the host exits `4` there.
- The skill installs with `npx skills add`, through the plugin marketplace, and with `rigz ai skills -i`.
- Scenarios with a prompt, expectations and forbidden actions test it, with stubbed tools.

## CI

| Job | Runs | Proves |
| --- | --- | --- |
| Ubuntu | Every push | GNU tools, apt, Go tests, lint, sandbox probes |
| macOS | A push that changes more than documents | BSD tools, bash 3.2 bootstrap, Go tests |
| WSL2 on a Windows runner | Main and nightly, when more than documents changed | `*.exe` interop, `WSLENV`, Windows paths |
| First run, dev container Feature | A push that changes what they install or run | The bootstrap, `rigz setup` and `rigz doctor` on a new machine; the Feature in two containers |

- A job is left out only when the change cannot break it: `scripts/ci-changes.sh` reads the changed files, and a test holds its rules.
  Documents are the Markdown files and `docs/`.
  A nightly run and a run by hand run every job.
- A release needs one run of `ci` on its commit in which every job passed, and a job that was left out counts as missing: `scripts/release-gate.sh` asks GitHub before `release` and `feature` publish.
  When the push of that commit left jobs out, run `ci` by hand on it before the tag (`gh workflow run ci.yml`).
- A push to main is never ended by the next one, so every commit that changes code gets its jobs.
- The shell tests run several at a time (`scripts/sh-tests.sh`); each has its own temporary folders.
- A module that declares two systems must pass on both.
- Each lesson of `lib/lint/lessons.json` has a lint pattern or a test on the system where it applies.
- Tests that need a person are tagged, skipped by name, and listed by `rigz doctor`.

Checks that every push runs:

- ShellCheck on every script, where each finding fails.
- The idiom lint, with one pattern per lesson.
- The Markdown lint.
- The drift test of the skill and the module documents against the registry.
- The test that every command belongs to a feature entry.

The WSL2 job runs on a Windows runner.
The image has WSL 2 and no distribution; `wsl.exe --install -d Ubuntu-26.04 --no-launch` installs one in under a minute.
Inside it, Windows programs are on `PATH`, `winget.exe` and PowerShell run, and `WSLENV` is empty.
`gsudo.exe` is not installed there, so the elevated paths stay untested.

CI cannot test the 1Password desktop integration, Mac App Store installs, GUI apps, or Docker on arm64 macOS runners.

## State of the implementation

Built as designed: the modules and their manifests, the five hooks with their statuses, `rigz setup`, `rigz doctor` and `rigz update`, the exit codes and reserved flags, the elevation through `rigz step`, the app catalog, a version and a `sha256` for every download of a script, overlays with their approval, `rigz module check`, `rigz migrate`, and the `rigz-cli` skill with its scenarios.

Four extension points are open.
The contract of each is in the head of the file that calls it.

| Point | The script that calls it | What the owner gives |
| --- | --- | --- |
| `ai.launch-route` | The agent runner of `ai-launchers` | `launch_route` changes the program, the environment and the arguments of an agent, leaves it direct, or stops the launch; `launch_route_check`; `launch_route_usage_url` |
| `sbx.kit` | `sbx run`, `build`, `setup`, `verify`, `doctor` (`modules/sbx/lib/kit.sh`) | `sbx_kit_dir`, and optional `sbx_kit_agents`, `sbx_kit_args`, `sbx_kit_setup`, `sbx_kit_verify`, `sbx_kit_check` |
| `sec.fleet-host` | `sec fleet -R` | `fleet_host_name`, `fleet_host_base`, `fleet_host_list`, and optional `fleet_host_scope` |
| `pkg.credentials` | `tool go` and `tool node`, with `-r` and `-c` (`lib/pkg-credentials.sh`) | `pkg_credentials_tools`, `pkg_credentials_check`, `pkg_credentials_write`; each owner runs in a shell of its own |

A point is added when a real overlay needs it, not before.

What differs from the design:

| Point | Now | Reason |
| --- | --- | --- |
| How a command runs | `rigz` starts the entry script itself; the generated justfiles are written when `rigz help` runs | No module has a `recipes.just`, and a normal run stays at one process |
| Bare command names | `rigz` itself takes the full path only; the command name of an overlay, a shim of `justz`, takes a bare name at a prompt | A full path, `rigz <group> <cmd>`, never becomes ambiguous |
| Shims of an overlay | An overlay gets one command name, in `cli` of a module, and no other shim; `rigz` never takes a name of another program | One name is one approval, and no shim of an overlay can hide a program on `PATH` |
| Two runs at the same time | Each generated folder gets its name in one rename; there is no lock | A second `rigz` sees all of a folder or none of it |
| A failed `check` | The modules that require it are still checked | A check changes nothing, and each finding is of use; `setup` and `update` skip them |
| A check of an optional tool | Always `ok`, with a note when the tool is not there | A tool that the user did not ask for is not a fault of the machine |
| Options of `rigz update` | `RIGZ_APPS_AUTOCLOSE=1` and `RIGZ_APPS_REOPEN=0`, not flags | The flags of the run belong to the engine; a hook reads its options from the environment |
| `--dry-run` of `rigz setup` and `rigz update` | Names each hook and runs none | No hook declares yet that it keeps the promise of a dry run; `rigz apps install -n` previews the apps |
| The package providers | The binary knows each source; the calls of the package managers stay in bash | These calls mostly start another program, and they were proven on real machines |
| The Mac App Store and the Windows host | `mas` calls `sudo` itself, and `gsudo.exe` elevates `winget` | Each is a program of a third party, outside the scripts of `rigz` |
| VS Code extensions, Homebrew formulas, winget packages | Not pinned | Each comes from a package manager that checks its own downloads |
| Renovate | It does not raise the pins of the downloads | A pin has a hash for each file; a person changes version, address and hash together. `just pins-stale` lists the pins that are behind, before a release, and the `pins` workflow each night, in one issue |
| What `rigz doctor` asks for | Only what `rigz setup` installs is a fault; a tool of a person (`gh`, `docker`, `bat`) is a note, and a step that only a person can do (a name for git, a sign-in to 1Password) waits for the person, with exit `3` | A first run on Linux ended ok in setup and failed in doctor; the `first-run` job of CI now runs the bootstrap, setup and doctor on Ubuntu and fails on a fault |
| A Windows host and a desktop as a need | `host` is a key of its own, for a module and for a command, with the words `windows` and `desktop`; `requires` stays a list of module ids | One kind of value for each key, and no change to the manifests that exist |
| The data lists that an overlay can change | Each owner names its lists in `lists` of its manifest, and the binary gives the scripts a copy with the files of the overlays applied (`RIGZ_LISTS`, `lib/lists.sh`). The app catalog has its own, older form: `{"apps": [...], "skip": [...]}` | The catalog is read by the binary and the other lists by bash scripts; one rule serves both |
| What leaves a data list | Nothing: an extension, a skill, a bundle or a formula that left a list stayed installed, and only the apps had a list of retired entries | `rigz` keeps the entries of every list and what left it (`<state>/lists/<owner>/<file>.left.json`). Each owner names what left and is still installed, and removes it after a question: `rigz ai skills -p`, `rigz ai mcp -p`, `rigz tool vscode -x left`, `rigz apps bundle -x`; `rigz tool chrome -L` gives the page of Chrome that removes an extension. What a person installed with the same tool stays: a skill counts only when the lock file of the `skills` CLI names the repository of the list, a server only when it runs the package of the bundle, and a formula that is a dependency or that another one needs is kept. A list with a fault in a file of an overlay changes nothing in the record, and a key that `rigz` renames (`renamed` in `lists`) has not left |
| The approval of an overlay | No `--yes`; without a terminal `rigz overlay add` ends with `3` | The approval is the security boundary, and a script must not give it |
| Two modules on a single-owner point | The later one is disabled with the reason, when it is an overlay module | A fault of an overlay must never stop `rigz` |
| Startup lines of `eza`, `lazygit`, `zoxide`, `nvm` and `go` | Their configure hooks write them to the startup file, with the mark "(managed by toolz)" | Each tool command finds and removes its own lines by that mark, also on a machine of the old tool |
| An old `TZ_*` variable | Read on every run, with a warning | A startup file that still exports one must not change what a command does without a word |
| Judgment about one command | In the references of the skill for most commands, not in `detail` | The drift test guards the references |
| Scenarios of the skill | Graded on the commands of a run; nothing in CI runs an agent | CI has no model key |
| `rigz update` and the binary | It does not upgrade `rigz` first and does not start itself again. The module `apps` upgrades every formula of Homebrew, `rigz` included, and a hint at the end names a newer `rigz` | A hint serves every way to install, also when the module `apps` is the one that broke; the binary looks itself for that reason (`cmd/rigz/newer.go`) |

Not built:

An issue holds the plan and the discussion of a line that has one.

- `rigz todo` ([#9](https://github.com/igorlino/rigz/issues/9)): a step that waits for a person is in the summary and the exit code of the run.
- The safety tags in `rigz help -j` ([#11](https://github.com/igorlino/rigz/issues/11)): the manifests carry `needs-sudo` and `read-only` only, and `rigz help -j` prints neither.
- The source of each text in `rigz help -j` and `rigz doctor -j` ([#10](https://github.com/igorlino/rigz/issues/10)).
- `--redact`: no command prints the value of a variable, and the registry marks none as secret.
- Profiles, tiers of modules and feature entries: `tiers` in the manifest of the core only arranges the groups of the help.
- A minimum version of `rigz` in a manifest, and the record of who asked for a package.
- The `rigz` binary in the sandbox image, and an entry of the skill in a plugin marketplace.
- `rigz fmt`, and `docs/lessons.md`: the lessons are in `lib/lint/lessons.json`.
- The picks of one person still in the lists of `rigz`: they leave for a personal overlay, and the lists become a neutral base.

Proven on one real machine: `rigz migrate`, `rigz setup` and `rigz doctor` ran on a Mac that had the old tool.
That Mac runs `rigz` now; what it has beyond the base is in a personal overlay, and the old name is a command name of `rigz`.

The dev container Feature is in a registry: `ghcr.io/igorlino/rigz/rigz` (`features/src/rigz`, tested by `scripts/test-feature.sh`).
It installs the binary of a release after a check of its `sha256`, and runs the bootstrap and `rigz setup` as the user of the container, without `sudo`, with the shell, `git`, Node.js, the agent CLIs and the skills.
`rigz` does not run as root, and stays so: in an image with root only the Feature installs the binary and says how to give the container a user.
It takes an overlay as an option and adds none: only a person can approve what an overlay brings, and the build of an image has nobody to ask.
So the build records the origin, and the Feature says the command to run each time a person attaches, until the overlay is there.
The workflow `feature` publishes it, on a tag and by hand; a version that the registry has stays as it is, so a change of the Feature needs a new `version` in `devcontainer-feature.json`.

The dev container tier of the launchers is built ([#6](https://github.com/igorlino/rigz/issues/6)): `rigz ai <agent> -s devcontainer` and the shims `dc-claude`, `dc-codex`, `dc-copilot` and `dc-agy` start the agent inside the dev container of the project (`modules/ai-launchers/lib/devcontainer-tier.sh`).
The person signs in inside the container, and a second Feature, `rigz-agents` (`features/src/rigz-agents`), keeps the sign-in: one volume for each agent and each container, the folder of the agent in the home folder as a link to it, and `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `COPILOT_HOME`.
Antigravity has no variable for its folder: in a container without a keyring it keeps its sign-in in a file below `~/.gemini`, and the link brings that folder into the volume.
The launcher adds that Feature when it starts the container, so a project names nothing; a container that another tool made without it is reported, and `--rebuild` builds it again.
The launcher passes no variable of the host to the container.
Two launches of one project at one time would each make a container, so the start holds a lock for the project (`dc-locks` in the state folder of `rigz`), and the second launch waits.
Without a terminal it asks nothing: an agent that is not signed in ends the launch with `3` and the command for a person.
With a terminal it starts the sign-in that works in a container: a device code for Codex and Copilot, `agy login --no-browser` for Antigravity, and Claude Code asks by itself.
The browser sign-in of Copilot does not work there, because it calls back to the container; and Copilot asks before it stores its token as plain text, which the other three agents do without a question.
It reads `.devcontainer/devcontainer.json` or `.devcontainer.json` and does not choose between named configurations.
It does not call the launch route of an overlay, takes no `-d`, and has no check with `-c`.
The launcher takes `rigz-agents` from the registry, where the workflow `feature` published version `0.1.0`.
A change of the Feature reaches the launcher only after a new `version` and a new run of the workflow.

Not proven:

- The tier on Linux and WSL2.
  A real container was built on a Mac with the Feature of this checkout: the volumes, the links, the rebuild that keeps a file, and the launch that ends with `3` without a sign-in.
  One person signed in to Claude Code there with a subscription, the session worked, and a rebuild of the container kept the sign-in.
  The same person signed in to Antigravity there with `agy login --no-browser`; a rebuild kept that sign-in too, and the session answered.
  Codex and Copilot were signed in there with a device code, and their sessions answered.
  A rebuild with all four signed in kept the four sign-ins, and each agent started after it without a new sign-in.
- A first run from nothing on a real Mac.
  The tests run it in a temporary home folder, with stand-ins for the package managers.
- Of a first run on a new WSL2 machine: the restart after Windows turns the features of WSL on, the first start of the distribution, where a person makes the Linux user, and every step that waits for a person.
  The runners prove the rest.
  The `first-run` job of CI runs the bootstrap, setup and doctor on Ubuntu, and `first-run-desktop` runs them under a virtual display, where the modules that need a desktop run.
  The `wsl2` job runs `bootstrap.ps1` for real on a Windows runner, twice, and then the same first run inside the distribution that the script installed.
- That an app opens a window in a real session of a Linux desktop: a virtual display has no session.

Planned next, in this order; the issue of each holds the plan and the discussion:

1. A first run on a real WSL2 machine, from nothing ([#7](https://github.com/igorlino/rigz/issues/7)): the PowerShell bootstrap, then a bootstrap inside the distribution that installs Homebrew and the formula, then `rigz setup`.
   The scripts are ready: `bootstrap.ps1` prepares Windows and ends with the lines that run `bootstrap.sh` of a release inside the distribution, after a check of its `sha256`.
   It installs only the two Windows programs that these steps need, `gsudo` and Windows Terminal; every other Windows app comes from the catalog.
   `rigz setup` installs the core apps of the catalog on WSL2 (the `install` hook of the `apps` module), because `rigz doctor` counts a missing one as a fault there; an optional app is a choice (`rigz apps install -k <app>`).
   On macOS the catalog is a list to choose from, and setup installs no app.
   With `-Plan` it changes nothing, and the `wsl2` job of CI runs that plan in the PowerShell 5.1 of a Windows runner, then the script itself, then `bootstrap.sh`, `rigz setup` and `rigz doctor` inside the distribution (`scripts/ci-wsl2.sh --first-run`).
   What no runner proves is the rest of a real run: the restart, the first start that finishes the distribution, and the steps that need a person.
   What that machine has beyond the base goes in an overlay too: the same one when the machines belong to one person, with a file for each system.
2. Linux with a desktop, as best effort ([#8](https://github.com/igorlino/rigz/issues/8)): the shared modules run, and the app catalog is empty until somebody brings entries, with `apt` or `flatpak` as a source.
   The `first-run-desktop` job of CI gives such a machine a virtual display and no app; what the apps do there waits for a person who uses one.
   Today such a machine gets the WSL2 form of the scripts of VS Code and Chrome, and the winget entries of the app catalog: each calls `winget.exe` and asks for a desktop, not for a Windows host.
   The check of the apps does ask: without a Windows host `rigz doctor` counts no Windows app as missing, while `rigz apps list` still shows the entries.
   Its app entries start in an overlay, and move to `rigz` when they are of use to others.

## Decisions

| Decision | Choice | Reason |
| --- | --- | --- |
| Windows | WSL2 only | The Windows host is reached from WSL |
| Audience | The author and a few developers; some bring modules | No registry or plugin API needed yet |
| Declarative layer | Own package handling, no mise | Not convinced by it as a dependency |
| Engine | New Go binary, separate from `justz` | `justz` stays a generic helper for `just` |
| Name | `rigz` | Short, free on Homebrew, npm and PyPI; a `rigz` crate exists on crates.io and was accepted |
| Distribution | Homebrew formula; core modules embedded in the binary | One install path on both systems; binary and modules cannot differ in version |
| Process sandbox | The sandbox of each agent, for now | A sandbox built by `rigz` is a project of its own; the limit is stated |
| Credentials of an agent in a dev container | The person signs in inside the container, and a volume for each agent and each container keeps the sign-in; an API key of the host, passed on request, may follow | The vendors do the same, and two containers never share one refresh token. A credential that the host passes in is as readable there, and it wins over a sign-in without a word. The microVM tier is the one that keeps a credential from the agent |
| Feature of the sign-in | A second Feature, which the launcher adds | A project that names an older rigz Feature gets the volumes too, and a person who uses the rigz Feature alone sees no change |
| Runner | `just` behind `rigz` | Reversible; recipes stay readable |
| Module shape | Folder per module, reached in three steps | One shape for core and overlays |
| Skill | Hand-written and committed, no generation | A skill teaches judgment; the tool states its own facts |
| Defaults | Small recommended tier in core | A first run that installs nothing is a poor start |
| Licence | MIT | |

Deferred, each with the event that reopens it:

| Idea | Why not now | Reopened when |
| --- | --- | --- |
| A version number for the `lib/` API | The core and the overlays have one author group | A second overlay author appears |
| A version in each extension point id | Four points, all new | A point changes its meaning |
| A collision disables one command, not the module | A module with a part missing is harder to reason about | A core release disables an overlay module in practice |
| A minimum version of `rigz` in a manifest | The core and the overlays have one author group | A second overlay author appears |
| A profile, as a named set of module skips | A personal overlay and the local file do that | A person needs two sets on one machine |
| An `after` field for order without a need | No case so far | Two modules need an order and neither requires the other |

Dropping `just` for users is reconsidered only if the bootstrap order fails on new machines, the generated justfiles cause bugs, or module authors ask for another runner.

## Sources

- [mise bootstrap](https://mise.jdx.dev/bootstrap.html)
- [mise dotfiles](https://mise.jdx.dev/dotfiles.html)
- [chezmoi FAQ](https://www.mintlify.com/twpayne/chezmoi/faq/general)
- [DSC v3 overview](https://learn.microsoft.com/en-us/powershell/dsc/overview?view=dsc-3.0)
- [WinGet Configuration](https://learn.microsoft.com/windows/package-manager/configuration)
- [Jarvy](https://docs.rs/crate/jarvy/0.3.0)
- [isetup](https://pypi.org/project/isetup/)
- [GitHub-hosted runners reference](https://docs.github.com/actions/reference/github-hosted-runners-reference)
- [Task, remote Taskfiles and their trust prompt](https://taskfile.dev/docs/remote-taskfiles)
- [aqua, policy for a repository](https://aquaproj.github.io/docs/reference/security/policy-as-code/git-policy/)
- [Terraform dependency lock file](https://developer.hashicorp.com/terraform/language/files/dependency-lock)
- [pnpm supply chain security](https://pnpm.io/supply-chain-security)
- [GitHub Actions metadata syntax](https://docs.github.com/en/actions/reference/workflows-and-actions/metadata-syntax)
- [Ansible check mode](https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_checkmode.html)
- [Dev container features](https://containers.dev/implementors/features/)
- [Starship init](https://github.com/starship/starship/blob/master/src/init/mod.rs)
- [antidote](https://antidote.sh/)
- [runner-images issue 9460, virtualization on arm64 macOS runners](https://github.com/actions/runner-images/issues/9460)
