# Changelog

Notable changes to `rigz`.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

### Fixed

- `rigz help` and the Homebrew formula name Linux beside macOS and WSL2.

## 0.3.1 - 2027-01-01

### Added

- A manifest can name the hooks that run a command as root, in `sudoHooks`.

### Fixed

- `rigz update`, `rigz setup` and `rigz doctor --fix` ask for the password only when a hook of that run can need root.
  `rigz update sbx` asked for it, because the command `rigz sbx kvm` of that module needs root.
- `rigz tool go -r` and `rigz tool node -r` no longer leave out, now and then, a module that brings credential files for more than one tool.

### Changed

- The lines that `rigz update` prints while it runs color their commands as the summary does, with flags in cyan.
- In a command that `rigz` tells you to run, `&&` has no color and a setting before the command, such as `RIGZ_APPS_AUTOCLOSE=1`, is magenta.
  Both were green like the command, so two commands on one row looked like one.

## 0.3.0 - 2027-01-01

### Added

- `rigz update` and `rigz doctor` end with a hint when a newer `rigz` exists: the two versions and how to update, for an install with Homebrew.
  For the binary of a release and in a dev container, `rigz update` gives the hint.
  It changes no exit code, `-j` has it in the field `rigz`, and `RIGZ_UPDATE_CHECK=0` turns it off.

### Changed

- A hook that stops before it reports a result names where: `failed: stopped at hooks/update.sh:34 (exit 1): brew_before="$(brew_versions)"`, where the summary said `failed: exited 1`.
- On a terminal, a command that the results of `rigz doctor`, `rigz setup` and `rigz update` tell you to run is green, with its flags in cyan.
  Only flags and placeholders had a color, so `rigz update apps` had none.
  This includes a command inside a line of the summary, such as `(review and bump: rigz sbx build -u)`; the text of an overlay stays without color.
  A hook marks such a command, `{{run: rigz sbx build -u}}`, and `rigz` takes the mark off; the line that `rigz update` shows while it checks the pins has the color too.

### Fixed

- `rigz update` no longer ends the modules `apps` and `ai-launchers` with `exited 1` before their first step when Homebrew cannot list one package, such as a cask whose folder has no version left.
  Nothing was upgraded then, `rigz` itself included, and the output did not say why.
- `rigz sbx doctor` no longer reports now and then that the builder cannot export OCI when it can.

## 0.2.0 - 2026-12-31

### Added

- A pinned download can have a `hold`: a newer version that was judged and is not taken, with the reason.
  `just pins-stale` lists such a pin as held and does not fail for it, until a version newer than that one comes.
  The app `sourcegit` on Linux has one: 2026.26 is the first release after its repository moved to another owner.
- `just pin-raise` prints what a program can check before it writes a pin of a source on GitHub: the age, the publisher against the one of the pinned release, the name that the repository has now, and each hash against the digest that GitHub keeps for the file.
  A difference is refused; `--force` takes a new publisher, a moved repository or a hold all the same, and no flag takes a hash that differs.
- The `pins` workflow runs `just pins-stale` each night and keeps one issue for the pins that are behind.
  It adds no check to a pull request.
- `bootstrap.sh` takes the places of Homebrew from `RIGZ_BREW_PLACES` when it names folders, as the scripts of `rigz` do.
- `rigz setup` installs the core apps of the catalog on WSL2, so that `rigz doctor` finds no fault after a first run.
  An optional app stays a choice, and setup installs no app on macOS or on a Linux without a Windows host.
- CI runs a first run under a virtual display (`first-run-desktop`), and the `wsl2` job runs `bootstrap.ps1` for real and then a first run inside the distribution.

### Changed

- `rigz setup` takes the two compromised eMudhra roots out of the trust of the system on Linux and WSL2, as `rigz sec distrust` does, and keeps the original bundle beside it.
  A new Ubuntu still trusts them, so `rigz doctor` reported a fault after a first run that no step of setup could end.
  `rigz sec distrust -r` puts the bundle back; on macOS the distrust stays a command that a person runs.
- `rigz doctor`, `rigz setup` and `rigz update` print the command that repairs a result on a row of its own, below `run:`, where they printed `fix: <command>` on one row.
  A person can select the row and copy the command alone; on a terminal its flags and placeholders have a color.
  A fix that is a sentence is printed after `do:`, and the fix of a hook of an overlay names the overlay.
  The key in the JSON is `fix`, as before.
- `rigz doctor` no longer prints the output of a check below a step that waits for a person or a restart: the message and the command say what to do, and the line `details: rigz doctor -v <module>` names the command that shows the output.
  The output of a failed check is printed as before.
- `rigz` has its first Go dependency, `github.com/igorlino/termtext`, a module without dependencies of its own that cleans text for a terminal.
- The color of `rigz apps list` follows the output alone: a terminal as standard output, `NO_COLOR` not set and `TERM` not `dumb`.
  Standard input no longer decides.
- The fix of three hooks is a command now, where it was a sentence: the shim of `ai-launchers` that was not written, `rigz` that is not on `PATH`, and the TLS check of `sec-audit`.
- On a Linux with a desktop and without a Windows host, `rigz doctor` no longer counts the Windows apps of the catalog as missing.
- The app `mdhero` on Linux is MDHero 0.2.13; it was 0.2.10.
- An external skill that is not installed is a fault: `rigz ai skills -i` and `rigz ai skills -c` end with `1`, so `rigz setup` and `rigz doctor` report the same.
  It was a warning in both, and `rigz doctor` said that the external skills were installed.
  With `RIGZ_SETUP_SKIP_INSTALLS=1` it stays a warning, because the install then leaves the external skills out on purpose.
- `just pins-stale` names a repository that has another name now and a release with another publisher, says why a source could not be read, and does not offer the release that GitHub marks as the latest to a pin at a later one.

### Fixed

- `rigz doctor` reported a full temporary folder or a full drive as a fault of the module `tool-tmp`, which no run of `rigz setup` can repair.
  It is a step that waits for a person now, with `rigz tool tmp -a` as the command that names what takes the space.
- `rigz migrate -j` printed what its steps and `justz` say on standard output, before the JSON; that text goes to standard error now.
- `rigz overlay list` no longer stops with a panic when a commit in the list of overlays is shorter than 12 characters.
- `just pin-raise <name> <version>` refuses a release that is younger than 3 days, as it did only without a version.
- On WSL2, the external skills install with the `npx` of Linux.
  An `npx` of a Node.js for Windows, which WSL finds through the `PATH` of Windows, installed them into the home folder of Windows; it is never started now.
- On WSL2, the font of Windows Terminal is set: the backup of `settings.json` copies the content only, because the Windows disk refuses a change of the times of a file.
  An edit that fails prints one line and no traceback.
- On WSL2, `rigz doctor` sees the VS Code and the 1Password CLI that `rigz setup` installed in the same session, where the `PATH` is older than the install.
  The hooks of `tool-vscode` find an install for one Windows user, and the `op` shim starts `op.exe` from the folder of its package when it is not on `PATH`.

### Security

- `rigz shell init` sourced the file `shell/init.zsh` of every folder of an approved overlay, also of a folder without a manifest, which the screen that approves the overlay does not show.
  Only the file of a module gets a line now.
- A module whose group or command has a name that is not a plain name (`^[a-z][a-z0-9-]*$`) is left out, as the schema always said.
  Such a name could add a line to a generated justfile.
  A description with a carriage return no longer reaches a generated justfile either.
- The version of a pinned download must be one plain word; `rigz pkg` refuses another one.
- Text that `rigz` did not write is cleaned before it reaches the terminal: what a hook reports and prints in a check, the lines of the screen that approves an overlay, the subjects of its commits, the reason that a module is left out, the names and descriptions of groups, commands and apps, and every message on standard error, the lists of `rigz pkg`, `rigz migrate`, `rigz apps` and `rigz module check`, and the descriptions that the completion offers.
  A control character, an escape sequence or a character that reorders text is printed as `�`.
- The command that is to run as root is shown with each argument in quotes when it needs them, so that an argument with a space is one argument on the screen too.

## 0.1.4 - 2026-12-31

### Added

- `rigz ai <agent> -s devcontainer` and the shims `dc-claude`, `dc-codex`, `dc-copilot` and `dc-agy` start the agent inside the dev container of the project, with the dev container CLI.
  The launcher passes no variable of the host, checks the sign-in before the session, and starts the sign-in that works without a browser on the host side.
  A lock for each project stops two launches from creating two containers.
  The tier is a toolchain and no boundary: the launcher says so at each start and names the `sbx-*` shim.
- A second dev container Feature, `ghcr.io/igorlino/rigz/rigz-agents`, at version 0.1.0: it keeps the sign-in and the settings of each agent in a volume of the container, so a rebuild keeps them.
- `rigz module check --strict` fails when a part of the check is left out because `zsh`, bash 5, `jq` or `shellcheck` is missing.
  Without the flag, the check names the part and goes on, as before; it now also names the lints when no bash 5 is found, which it left out without a line.
- The README, the website and `docs/overlays.md` say what an overlay gets from `rigz` and `justz`, with the real output of a small overlay that has a command name of its own.
- The skill `rigz-overlay-authoring` (1.5.0) says when to propose a command name, how to write a manifest as the help page that it is, and what a command with the name of a command of `rigz` does to the bare name.
- A website, published from `site/` by the workflow `pages`, with `llms.txt` for agents.
- An entry of the external skills without a `name` stands for every skill of its repository: `{ "repo": "owner/skills" }`, with `"except": [...]` for the skills to leave out.
  `rigz ai skills -i` asks the repository what it has, so a skill that is new there installs with the next `rigz setup` or `rigz update`, and no list changes.
  An overlay mixes both kinds of entry; the key of an entry for a whole repository is its `repo`, which `keyOr` of a list in a manifest names.
  `rigz ai skills -p` also removes a skill that its repository no longer has or that `except` names, after the question.
- The skills of `justz` (`justz-cli`, `justfile-authoring`) install with the external skills.

### Changed

- The documentation has pages for a person who uses `rigz`: installation, getting started, commands, configuration, security, migration, a page for agents, a comparison with other tools and an FAQ.
  They name only what the binary does; `docs/design.md` keeps the architecture, the contract of a module and what is designed and not built.
  `docs/writing-docs.md` says which page owns which fact.
- The list of the external skills names `igorlino/agent-skills`, `igorlino/gik` and `igorlino/justz` as whole repositories, in the place of one entry for each skill.
  A file of an overlay that leaves out one of these skills by its name in `skip` now names a key that the list does not have: use `{ "repo": "igorlino/agent-skills", "except": ["<name>"] }` in `entries`.
- The README is a front page: what `rigz` is, why, its state, a quickstart and the list of pages.
  Its banner shows `rigz doctor` and `rigz doctor --fix`, real output that a test compares with the binary.

### Fixed

- The help of a command name showed the old commands after a change of a manifest, until a command of a module ran.
  `rigz help` and `rigz module` now write the files of the name again too, and the bare name and a bare group of it ask `rigz` before they show their page.
- `docs/installation.md` says how to install, update and remove `rigz` as the binary of a release; it named Homebrew only.
- The skill `rigz-cli` (2.2.1) and `docs/why.md` name Linux beside macOS and WSL2.

## 0.1.3 - 2026-12-30

### Added

- The dev container Feature is in a registry: `ghcr.io/igorlino/rigz/rigz`, at version 0.2.0.
  `rigz tool devcontainer -s` prints the lines with that address.
- `bootstrap.ps1` takes `-Plan`: it prints what it would do on a Windows machine, changes nothing, and needs no elevation.
- A workflow for the CI of an overlay on GitHub Actions (`templates/overlay/ci/check.yml`, and in the assets of the `rigz-overlay-authoring` skill).
  It installs one release of `rigz` after a check of its build attestation and its `sha256`, installs what the lints need, and runs `rigz module check` and `rigz module test` on Ubuntu and macOS, with no secret.

### Changed

- `bootstrap.ps1` is the script of `rigz` now, not of the old tool.
  Its last steps run the bootstrap of a release inside Ubuntu, after a check of its `sha256`; they no longer name a clone of a repository or a recipe.
  It installs `gsudo` and Windows Terminal only; 1Password, Docker Desktop and VS Code come from the catalog, with `rigz apps install`.
  `-Distro`, `-Apps` and `-NetworkingMode` take plain names only.

## 0.1.2 - 2026-12-30

### Added

- `rigz module test <folder>` runs the tests of a module of an overlay, or of every module of one: each `tests/test-*.sh` in a temporary home folder in which the overlay is in use, with `rigz` on the `PATH`.
  A test calls a command of the overlay through `rigz`, without a registration, so the CI of an overlay can run it.
  The `test` recipe of `templates/overlay` calls it.
- `rigz module check` holds the scripts of a module of an overlay to four rules of `rigz`: no `uname`, no `sudo`, no write to a startup file, no download that runs in a shell.
  A fault names the file and the line; `# idiom-ok: <rule>` at the end of a line allows one justified case.
- A second skill, `rigz-overlay-authoring`, for a coding agent that writes or changes an overlay: where a change belongs, the manifest, the lists, a command name, a move from an old workstation repository, and a release.
  It is optional: `rigz ai skills -i -s rigz-overlay-authoring` installs it.
  It also covers the shell code of a module, the test of a hook with stand-ins, and what to do with a secret that an old repository holds in plain text.
- A dev container Feature (`features/src/rigz`): it installs `rigz` and sets up the shell, `git`, Node.js, the agent CLIs and the skills for the user of the container, without `sudo`.
  It is not in a registry yet.
  Its option `overlay` names an overlay; the build adds none, and the container says the command to run each time a person attaches, until the overlay is approved and there.
- `rigz shell init bash` prints the lines that load the completion of `rigz` and of the command names of the overlays in bash.
  The shell code of the modules stays code for zsh, and the line in `~/.bashrc` is the person's to add: `eval "$(rigz shell init bash)"`.
- The help of a command name of an overlay says, below its heading, that the name is `rigz` with that overlay, whose lists the overlay changes, and that `setup`, `update` and `doctor` work on the whole machine.
- `rigz bootstrap` takes modules or groups, and limits `rigz setup` to them.
- `rigz` records what left each data list, of `rigz` or of an overlay.
  `rigz ai skills -c` names the skills that left and are still installed, and `rigz ai skills -p` removes them after a question.
  `rigz tool vscode -c` says which uncurated extensions left the list, and `rigz tool vscode -x left` uninstalls only those, after a question.
  `rigz ai mcp -p` uninstalls the bundles that left, after a question.
  A skill or a server of the same name that you installed yourself, from another repository or with another package, is left alone.
  A key that `rigz` renames is named in `renamed` of its list, so that a file of an overlay with the old key is told and nothing is offered for removal.
  `rigz apps bundle -l` lists what left the Brewfile, and `rigz apps bundle -x` uninstalls the formulae that nothing else needs, after a question.
  `rigz tool chrome -L` lists the Chrome extensions that left the list and are still installed, with the page of Chrome that removes each.
- An overlay can ask for a command name of its own (`cli` in a module, such as `kit`): `rigz` under that name, with the help and the bare command names of `justz`.
  `rigz overlay add` shows it for approval, and `rigz overlay names` writes or checks it.
  The name completes in zsh, and `rigz help -j` lists it under `names`.
- Completion in zsh for `rigz`, and for the old names `tz` and `tzh` on a migrated machine: groups, commands and flags, with those of the overlays, the words of `overlay`, `module` and `pkg`, and the modules after `doctor`, `setup` and `update`.
  The startup block of `rigz` loads it; it needs `justz`.
- `rigz bootstrap -o <folder or git address>` adds an overlay before `rigz setup`.
- `rigz setup` installs `justz`, which the help with examples and the command names need.
- `templates/overlay`: a justfile with `check`, `lint`, `test`, `dev` and `status` for the author of an overlay, and its `config/commands.json`, so that a bare `just` there shows a page in the style of `rigz help`.
  The justfile imports the recipes of `rigz`, so a command of `rigz` runs in the folder of an overlay too (`just ai claude`).
  Its registry imports that of `rigz`, so a bare `just` shows one page, and `justz check` there reports nothing about a command of `rigz`.
  This needs `justz` 0.14.0 or newer.
- A command name of an overlay, and the old name `tz`, answer `--version` with the version of `rigz` (with `justz` 0.14.0 or newer).
- `rigz tool devcontainer` checks the `devcontainer.json` of a repository for `rigz`, prints the lines that add the Feature, and installs the dev container CLI.

### Changed

- A bare `rigz`, and a group without a command (`rigz ai`), show the page of the help, as `justz` presents it, when `justz` is on the machine.
  `rigz -h` prints the usage as before.
- On a migrated machine with `justz`, the old names `tz` and `tzh` are a shim of `justz` on files of `rigz`, as the command name of an overlay is, and no longer plain scripts.
  A bare command name works again (`tz git` is `tz tool git`), `tz --which <name>` shows what runs, and the pages say `tz`.
  `rigz migrate`, `rigz setup core` and `rigz overlay names` write the shim; `rigz doctor` names plain scripts that are still there, and `rigz doctor --fix core` replaces them.
  Without `justz` the plain scripts stay.
- A command that fails under a command name, or through `just` in the folder of an overlay, no longer gets a second error line from `just`.
- A group without a command under a command name (`kit ai`) shows the page with that name.
- `rigz` keeps the files of a command name in step with the modules on every run, so a name knows a new command after an upgrade.
  `rigz update` writes them with the `rigz` that the update brought.
- When `justz` gives no shim for a command name, `rigz` says that the reason of `justz` is above its own line, and what to do.
- The core check no longer asks for Go or for a git client of `gik`: `rigz setup core` installs neither, so each is a note.

### Fixed

- The completion offers the words of a command of the binary, such as `rigz overlay names`, on a machine without `justz` too.
- `rigz tool vscode -V` and `rigz tool chrome -V` named two faults of the manifest of `rigz` whenever an overlay added or left out an entry.
  They compare the manifest with the list of `rigz` itself now, and still read every entry of the changed list.
- `rigz doctor <module>` for a module without a check hook said "0 modules checked: ."; it says now that the module has no check hook.
- `rigz module check` of an installed `rigz` failed on every overlay with a script: the binary did not carry the policy file of the shell lint, so ShellCheck stopped with no fault to show.
- An installed `rigz` did not carry the skill `rigz-cli`, so `rigz setup` installed no guide for agents and the skill of the old tool stayed.
  The check of `ai-skills` fails now when the skill is not there.
- `rigz overlay add` with the address of a private repository said only that `git clone` failed.
  It now says which address works.
- `rigz module check` passed a module of an overlay with a list file that `rigz` would not read, because the module did not name the owner of the list in `uses`.
  It fails now and names the module to add.
- `rigz migrate` left the entry of the old tool in the shim list of `justz`, and `justz shim doctor` then reported a fault.
  It removes the entry now, also on a machine that migrated before; the shims of `rigz` stay.
- `rigz migrate` did not see the help shim `tzh` that `justz` writes today, so the old one stayed and the new one was refused.
- `rigz help` did not list the groups of an overlay on its first page; they have a part of their own now.

## 0.1.1 - 2026-12-29

### Added

- An overlay changes every curated list, not only the apps: the VS Code extensions, the Chrome extensions, the MCP bundles, the external skills and the Brewfile.
  A module of the overlay names the owner in `uses` and has a file of the same name in its `data/`, with entries to add or to put in the place of one, and keys to leave out.
  `rigz` checks each entry before a script reads it, and names an entry of its own that changed since an overlay put another in its place.
- Linux is no longer taken for WSL2.
  A module or a command says in `host` of its manifest that it needs a Windows host or a desktop; on a server, in a container and on a CI runner such a module is disabled with the reason, and such a command ends with `4`.
- The bootstrap runs on Linux too: a server, a container, WSL2.
  It installs what Homebrew needs with `apt-get`, then Homebrew, the prerequisites and `rigz`, and it writes the `PATH` of Homebrew to `~/.profile` as well.
- The `first-run` job of CI runs the bootstrap, `rigz setup` and `rigz doctor` on a new Ubuntu, and fails when doctor finds a fault after setup.
- The recipes of the repository are documented in `just/commands.json`: `just` and `just help <recipe>` show them with `justz`, and `just check` keeps the file and the justfile in step.
- CI scans every commit for a secret with gitleaks, pinned by version and `sha256`; `just secrets-check` does the same on a machine.

### Changed

- The bootstrap installs `rigz` from the Homebrew formula, after the step that trusts this one formula.
- `rigz setup` and `rigz doctor` agree on what a machine needs.
  Setup installs `eza`, `lazygit`, `zoxide`, the curl of Homebrew, a Node.js of nvm and the tools that `rigz` itself needs; a tool of a person is a note in doctor, and a name for git or a sign-in to 1Password waits for the person (exit `3`).
- A module runs after the modules it names in `uses`, where the order is free.
- The security audit runs without the module of VS Code.

### Fixed

- The bootstrap script that was downloaded alone no longer points `rigz` at the folder of the download instead of the modules of the binary.
- A key to leave out that the app catalog no longer has stopped every `rigz apps` command; it is a line now.
- The external skills were left out on a new machine, because their install ran before that of Node.js.

## 0.1.0 - 2026-12-29

### Added

- The `rigz` binary for macOS and WSL2, with its modules inside: the groups `ai`, `apps`, `sbx`, `sec` and `tool`.
- `rigz setup`, `rigz doctor` and `rigz update`, which run the hooks of every enabled module, with one set of exit codes and reserved flags for every command.
- The app catalog of each system, and a version and a `sha256` for every file that a script downloads.
- Overlays: modules that are not part of `rigz`, registered after an approval at a terminal, with four extension points.
- `rigz migrate`, which moves a machine from the old tool (`tz`) and deletes nothing.
- The `rigz-cli` skill for coding agents, with scenarios and a grader in `evals/`.
- The release workflow with build provenance, and the script that writes the Homebrew formula.
