# Security

`rigz` runs scripts on a developer machine, and a few commands with root.
This page says which boundaries it keeps, how, and which it leaves open.
To report a vulnerability, see [SECURITY.md](../SECURITY.md).

## Boundaries

| Boundary | What must not happen |
| --- | --- |
| User to root | Code that the user account can change runs as root |
| Agent to the setup of the user | An agent changes what `rigz` or the shell runs later |
| Overlay to core | An overlay changes core behaviour and nobody sees it |
| Network to machine | A downloaded file runs before it is checked |

A process that already runs as the user, outside a sandbox, is out of scope.
It can change the startup files without `rigz`.

## Root

- `rigz` refuses to run as root or with `sudo`.
- No script runs as root, and no script calls `sudo`; a lint fails on it.
- The binary runs one command at a time with root, from a list of arguments and never from a shell string.
- Only a module that has a command with the tag `needs-sudo` can ask for it.
- In `rigz setup`, `rigz update` and an uninstall, `rigz` asks for the password once and renews the ticket each minute, for 2 hours at most.
  It asks only when a hook of that run can need root.
  A single command asks when it needs root.
- With `RIGZ_ROOT` set to a checkout, `rigz` asks before the first command that runs as root.
  Without a terminal it ends with `3`.

## Files that rigz runs

- The binary holds its modules and the shared library.
  Before every run it compares each unpacked file with the binary, by content and by mode.
- A changed file is kept as a copy below `~/.local/state/rigz/changed/`, restored and reported.
- The check does not stop a change between the check and the run.
  That is the reason for the rule that no script runs as root.
- The check covers the files of the binary; it does not see a file that was added to the folder.

## Downloads

- A file that a script downloads and then runs, unpacks or installs is pinned: a version, and an address and a `sha256` for each system and architecture.
  An entry without a hash fails the check of the module.
- `rigz pkg fetch` downloads the file and checks the hash; a file that does not match is deleted, and the command fails.
  `rigz pkg list` shows the pins.
- No script pipes a download into a shell or into `tar`; a lint fails on it.
  An installer script is downloaded, checked and then run.
- The Homebrew installer in the bootstrap is pinned to a commit and a hash.
- An app from a disk image or a `.deb` carries its pin in the catalog.
- MCP bundles keep their integrity fields and image digests, and a test fails without them.
- Homebrew trust is given for one formula or one cask, never for a tap.

Not pinned, and accepted:

| What | Why |
| --- | --- |
| Homebrew formulas and casks, winget packages, VS Code extensions | Each comes from a package manager that checks its own downloads |
| The agent CLIs from npm or Homebrew, and the `skills` CLI | They follow their newest release; on Linux `rigz` installs them from npm with `--ignore-scripts` |
| The skills of other repositories | Installed by name from their repository, with no commit |
| The base image and the tools in the image of the sandbox | The image build downloads its tools by version, without a hash |

`rigz update` looks for a newer `rigz`; it installs none by that check.
With Homebrew it runs `brew update` when the module `apps` failed in that run; the binary of a release asks `github.com` for the address of the newest release, and sends nothing about the machine.
Only a plain version number from the answer is printed.

The quarantine attribute of a downloaded app stays; one app of the catalog, PeaZip, has an install hook that removes it.

The hash of a pin proves that every machine gets the file that was hashed, not that the file is good.

## Overlays

An overlay is code of another repository that runs with your rights.

- Only a person registers one.
  `rigz overlay add` prints what the overlay brings and asks: its modules, commands, app entries, hooks, shell code, extension points, the modules that it stands in for, the modules that may run a command as root, its downloads, the lists that it changes, and a command name.
  No flag answers for the person; without a terminal the command ends with `3` and changes nothing.
- An overlay from git is pinned to a full commit hash.
  `rigz overlay add` turns a branch or a tag into the commit that it names at that moment, and only `rigz overlay update` moves the pin.
- The approval covers a content, not a name.
  `rigz` stores a hash of the files of the overlay.
  Each run compares the sizes and the times of the files; `rigz setup`, `rigz update`, `rigz doctor` and every command that runs as root compare the full hash.
- An overlay that differs is left out, with the reason "changed since approval".
- `rigz overlay update` prints the new commits and what changed in what the overlay brings.
  It asks again when the new content brings a hook, shell code, an extension point, a module that it stands in for, a right to root, a download or a list that the approved content did not have.
- An overlay cannot take the place of a module of `rigz` by itself.
  The person disables the module first: `rigz module disable <id>`.
- `rigz overlay add --dev <path>` uses a folder as it is, without a pin and without a check of its content, for the author of an overlay.
  `rigz overlay list` marks it, and `rigz setup`, `rigz update` and `rigz doctor` print a notice.
- `rigz module list` marks each extension point in use and the overlay that uses it.
- `rigz doctor` lists every disabled module with the reason.

## Text on the terminal

A name, a path, a description or a message that `rigz` did not write can hold escape sequences, and a terminal acts on them.
`rigz` cleans such text before it prints it, with the module `github.com/igorlino/termtext`, its one Go dependency.

- What a hook reports, and the output of a check that `rigz` keeps, is cleaned by the engine; the colors of the output stay.
- The screen on which a person approves an overlay shows each line as one row, so a name in the overlay cannot hide a row or draw one.
- A command that is to run as root is shown with each argument as a shell needs it, and an argument with a control character is shown with that character written out.
- Every message of `rigz` on standard error is cleaned on its way out.
- On standard output, `rigz` cleans each foreign text where it prints it: the lists of `rigz pkg`, `rigz migrate`, `rigz apps` and `rigz module check`, and the descriptions that the completion offers.
  Standard output as a whole is not cleaned, because a shell evaluates it and a script reads it.
- What a hook prints while it runs in `rigz setup` and `rigz update` goes to the terminal as it is: an installer needs the terminal for its progress and its questions.
  A hook is code that the person chose to run, with an overlay only after an approval.
- JSON holds the texts of a result cleaned, and every other value as it is: do not print the JSON of an overlay on a terminal without a tool that escapes it.

## Shell code

- The shell code of a module is a static file, and `rigz shell init` prints one guarded `source` line for each.
- A module of an overlay does not write to a startup file; `rigz module check` fails on it.
  Five tool modules of `rigz` (`eza`, `lazygit`, `zoxide`, `nvm`, `go`) write a marked line of their own, and remove it by the mark.
- A shell file of an overlay is part of the approved content, like its scripts.
  Only the file of a module gets a line: a folder of an overlay without a manifest is not on the screen that approves the overlay, so its `shell/init.zsh` is never sourced.
- A group and a command have a plain name (`^[a-z][a-z0-9-]*$`), as the schema says: `rigz` leaves out a module with another name, because the name becomes a recipe of a generated justfile and a word of the shell.

## Agent sandboxes

`rigz ai <agent>` and the shims start a coding agent in one of three tiers.

| Tier | Shims | What it is |
| --- | --- | --- |
| The sandbox of the agent | `s-claude`, `s-codex`, `s-agy`, `s-copilot` | What the agent itself enforces; `rigz` builds no process sandbox of its own |
| A microVM | `sbx-claude`, `sbx-codex`, `sbx-agy`, `sbx-copilot`, `rigz sbx run` | A Docker Sandbox; it mounts only the current folder and the folders that you name with `-d` |
| The dev container of the project | `dc-claude`, `dc-codex`, `dc-agy`, `dc-copilot` | The agent runs inside the dev container, with the toolchain of the project; it is not a sandbox |

The limits of the first tier:

- The protection differs for each agent.
  Antigravity and Copilot cannot enforce a read-only folder (`-d <path>:ro`); the launcher warns, and the microVM tier enforces it.
- `s-claude` with the Seatbelt mode denies writes to `~/.zshrc`, `~/.bashrc`, `~/.profile`, `~/.gitconfig` and `~/.ssh`.
  The other three launchers add no such list.
- A launcher passes a flag that it does not know to the agent, so a flag of the agent that turns off its permission prompts still works there.

The microVM tier:

- `rigz sbx run -Y` turns off the permission prompts of the agent; the microVM is the boundary.
- With `rigz sbx run -H` a credential stays on the host and the proxy of the sandbox injects it.
  Without `-H` you sign in inside the sandbox.

The dev container tier:

- A dev container is not a boundary for code that you do not trust; the launcher says so at each start.
- You sign in inside the container, once for each project.
  A volume of that container keeps the sign-in, also when the container is built again; the Feature [`rigz-agents`](../features/src/rigz-agents/README.md) makes the volume, and the launcher adds it.
- The agent can read its own sign-in, and so can every program that runs as the user of the container.
  A container has no keyring, so each agent keeps its sign-in in a plain file of its volume; Copilot asks before it does.
- The launcher passes no variable of the host to the container: a key or a token in your shell does not reach the agent.
- Without a terminal the launcher asks nothing.
  When the agent is not signed in, it ends with `3` and names the command to run in a terminal.
- A container that an editor made has no volume for the sign-in: the launcher ends with `4`, and `--rebuild` builds the container again.

When in doubt, choose the microVM.

## Secrets

- `rigz` works with references to secrets (`op://...`), and the 1Password CLI reads the values.
- `rigz migrate` keeps the modes of the files that it copies.
- `--yes` guards against accidents.
  It is not a boundary; the sandbox and the permissions of the agent harness are.

## Releases

- A release is built by a workflow on a tag, never on a machine, with every action pinned by its commit.
- Nothing is published from a commit without a run of `ci` in which every job passed; see "CI" in [the design](design.md).
- Each release publishes checksums and build provenance for the binary and both bootstrap scripts: see "Verify a release" in [Installation](installation.md).
- The install instructions name a version, and show the check before the run.
- The Homebrew formula pins the hash of the archive.
  Homebrew does not verify the provenance.

## CI workflows

- Workflows have read permissions by default and do not use `pull_request_target`.
- A workflow that publishes takes its permissions in its job: `release` writes the release and its attestations, `feature` writes the package of the dev container Feature.
- The release is built without a cache, so a file that an earlier run left cannot get into it.
- The CLI that publishes the Feature is one version, used only when its `sha256` is the pinned one.
- No workflow of a pull request uses a secret.
- The `secrets` job runs gitleaks on every commit of the history: on each pull request, each push to `main`, and each night.

## Upstream updates

What `rigz` depends on changes, and a person decides each change.

| What | Who notices a new version | Who decides |
| --- | --- | --- |
| Go modules, GitHub actions | Dependabot, each week | The checks of the pull request, then a person |
| A tool of CI with a `# renovate:` comment above its version | Renovate; `just pins-check` fails when two pins of one tool differ | The checks, then a person |
| A download of a module, with its `sha256` | The `pins` workflow, each night, in one issue; `just pins-stale`, before each tag | A person; `just pin-raise <name>` writes the pin, or a `hold` in the pin says why not |

- Renovate reads only what `renovate.json` names, and waits 3 days after a release.
  It does not raise the pin of a download: the version, the address and the hash change together.
- A new version is judged before it is taken; the `upstream-release-assistant` skill of `igorlino/agent-skills` has the steps.
  Read every release in between, the security advisories and the license; say whom a change reaches; end with merge, wait or skip.
- A download that `rigz` hands to a machine and never runs in a test (a `.deb`, a disk image, an installer) has three rules more: the release is 3 days old or older, the publisher is the one of the release before, and the hash agrees with a checksum or an attestation of the publisher where one exists.
  `just pin-raise` checks what a program can, for a source on GitHub, and prints it before it writes: the age, the publisher against the one of the pinned release, the name that the repository has now against the one in the address, and each hash against the digest that GitHub keeps for a file of a release.
  It refuses a young release without `--young`, a hash that differs always, and each other difference, or a fact that it could not read, without `--force`.
  The rest stays a step for a person: the releases in between, the advisories, the license, what the file holds, and a checksum file or an attestation of the publisher.
  A digest that agrees proves that GitHub serves the file that was put into the release, not that the file is good.
- A version that was judged and is not taken gets a `hold` in its pin, next to `version`: `{"version": "<that version>", "reason": "<why>"}`.
  `just pins-stale` then lists the pin as held, with the reason, and not as behind; the hold ends by itself when a newer version comes.
- The `pins` workflow runs `just pins-stale` each night and keeps one issue: opened for a pin that is behind, closed when none is.
  It is a report: it adds no check to a pull request, and a pin that is behind fails nothing.
  Only a tag waits for it: before one, every pin is the newest or held.

Settings of the repository on GitHub, which no file here shows: two rulesets, `release tags` and `main`, let only an admin create, move or delete a tag `v*` and push to `main`; GitHub refuses a push with a token of a known provider; Renovate is the hosted app, for this repository alone.
To remove Renovate: take the repository out of the app on GitHub, and delete `renovate.json` and the comments.
