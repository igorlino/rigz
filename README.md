# rigz

<!-- rumdl-disable-next-line MD033 -->
<a href="https://igorlino.github.io/rigz/"><picture><source media="(max-width: 700px)" srcset="docs/assets/banner-narrow.svg"><img src="docs/assets/banner.svg" alt="rigz banner. A terminal runs rigz doctor, which reports two modules as ok and one fault, tool-zoxide, with the command that repairs it. Then rigz doctor --fix repairs that module, and all three modules are ok. Links to the rigz website."></picture></a>

**One binary that sets up, checks and repairs a developer machine on macOS, Linux and WSL2.**
Each tool is a small module with a check and a repair; what only you or your company need lives in a private overlay, not in a fork.

```text
$ rigz doctor
  ✅  tool-git         git signs and connects through the 1Password agent
  ✅  tool-node        nvm and Node.js LTS are there
  ❌  tool-zoxide      failed: zoxide or its shell hook is missing
        run:
          rigz setup tool-zoxide

3 modules checked: 1 failed, 2 ok.
Repair what rigz can repair: rigz doctor --fix
$ rigz doctor --fix
  ✅  tool-git         git signs and connects through the 1Password agent
  ✅  tool-node        nvm and Node.js LTS are there
==> tool-zoxide (install)
  ✅  tool-zoxide      zoxide and its shell hook are there

3 modules checked: 3 ok.
```

`rigz doctor` changes nothing.
`rigz doctor --fix` repairs only the modules that the check named.

## Why

A Brewfile and a dotfiles repository describe a state: these packages, these files.
A machine also needs work that is a command: a check that says what broke and repairs it, git that signs through 1Password, a security audit, a coding agent that runs in a sandbox.
`rigz` is that half, with the installs it needs.

- **One code base** for macOS and Linux; Windows is reached through WSL2.
- **A check for every module**, and the same exit codes and JSON in every command, so an agent can rely on them.
- **Yours stays yours.**
  Your apps, extensions and identities go in an [overlay](docs/overlays.md) that `rigz` loads only after you approved its content.

Use a dotfiles tool such as chezmoi beside it, or instead of it when files are all you need: [docs/why.md](docs/why.md) compares them.

## Status

`rigz` is at an early stage: version 0.1, one author, and a design that still moves.
It runs daily on macOS, and CI runs a first run on Ubuntu.
A first run on a real WSL2 machine is not proven yet, and a Linux desktop gets no app catalog.

## Quickstart

```sh
brew trust --formula igorlino/tap/rigz    # Homebrew trusts one formula of a tap, never the whole tap
brew install igorlino/tap/rigz
rigz doctor                               # the state of the machine; changes nothing
rigz setup -n                             # the steps that a setup would run
rigz setup
```

A new Mac, a new Linux without Homebrew, a new Windows and a dev container each have a first step of their own: [docs/installation.md](docs/installation.md).
Then follow [docs/getting-started.md](docs/getting-started.md).

## What you get

| Group | What it does |
| --- | --- |
| `rigz doctor`, `setup`, `update` | Check, set up and update every module, or one |
| `rigz tool` | Git with 1Password signing, Node.js, Go, VS Code, Chrome, the shell and its tools |
| `rigz apps` | Desktop apps from a catalog, and the Brewfile |
| `rigz sec` | Audits of dependencies, secrets, file permissions and TLS; scans of many repositories |
| `rigz ai`, `rigz sbx` | Claude Code, Codex, Antigravity and Copilot in the sandbox of the agent, in a microVM, or in the dev container of a project |
| `rigz overlay`, `rigz module` | Your own modules, and which modules this machine leaves out |

`rigz` lists the commands of your machine, and `rigz <group>` the flags of each.

## Your own tool on top

`rigz` has many commands, and a person in your team needs few of them.
An overlay is a repository of your own that `rigz` loads beside its modules, with no fork.
It can ask for a command name, and then your team types `kit`: `rigz` is the engine below it, and nobody has to learn it.

You write a manifest and one script for each command.
`rigz` and [`justz`](https://github.com/igorlino/justz) give the rest:

- **A command that explains itself.**
  `kit` shows your groups before those of `rigz`, `kith status` one command with its examples, and the Tab key completes groups, commands and flags.
  A bare name finds its group (`kit git` is `rigz tool git`), and a wrong name gets the nearest one.
  All of it comes from the manifest, from every folder.
- **Check, set up, update.**
  The hooks of your module run in `kit doctor`, `kit setup` and `kit update`, with the rest of the machine.
- **A new machine in one command.**
  Once `rigz` is installed, `rigz bootstrap -o <git address>` brings what it needs, your overlay and its name, after one approval.
- **A repository that is checked.**
  `rigz module check` lints the manifest and the scripts, `rigz module test` runs your tests in a temporary home folder, and a workflow does both on macOS and Ubuntu.
- **Trust that each person gives.**
  `rigz` shows what the overlay brings, pins it to one commit, and asks again only when it brings more.

<!-- overlay-demo: the output of scripts/banner-demo.sh -o, without the rows of the core -->
```text
$ kit

  kit (rigz)  — rigz with the overlay kit. Its setup, update and doctor work on the whole machine.

  From overlays  (run without args to see sub-commands)
    net                 # Network of the team

  Commands  (run without args to see sub-commands)
    ai                  # AI Coding Agents & Token Optimizations
    apps                # Desktop Applications & Brewfile
    sbx                 # Docker Sandboxes (MicroVM Isolation)
    sec                 # Security & Fleet Auditing
    tool                # Developer Tooling & Runtimes

  Run justz help --expanded for the full command reference.

$ kith status

  kit net status
  ──────────────────────────────────────────────────────────────────────────────────────
  Show the state of the gateway
  Tags: read-only

  Examples

    The state of the gateway, for a tool
    $ kit net status -j

  Options
    -h, --help  Show help message
    -j, --json  Print JSON

$ kit status
gateway: up
$ kit --which git
tool git
```

The block leaves out the ten commands of the binary, which the first page lists above your groups.

It works small too: a personal overlay can be one manifest of five lines and a list of apps or editor extensions.
[docs/overlays.md](docs/overlays.md) says what an overlay gets, what it can change and how to write one.

## What it does to your machine

- **No script runs as root.**
  `rigz` refuses `sudo`, and runs the one command that needs root itself.
- **A download is pinned.**
  A file that a script downloads and runs has a version and a `sha256`, and no script pipes a download into a shell.
- **An overlay needs your yes.**
  `rigz` shows what an overlay brings, registers it only at a terminal, and leaves it out when its files change.
- **It keeps what it did not write.**
  It writes shims to `~/.local/bin` and one marked block to `~/.zshrc`, and never replaces a file of another tool.

[docs/security.md](docs/security.md) has the boundaries, and what is not pinned.

## For agents

A coding agent finds the commands with `rigz help -j` and reads results with `-j`.
The `rigz-cli` skill teaches it when to stop for a person: `rigz ai skills -i` installs it.
[docs/prompt-guide.md](docs/prompt-guide.md) has the prompts to copy, and [docs/for-agents.md](docs/for-agents.md) the contract.

## Documentation

| Page | Read it to |
| --- | --- |
| [Getting started](docs/getting-started.md) | Go from an installed `rigz` to a machine that is set up |
| [Installation](docs/installation.md) | Install on a Mac, a Linux, a Windows or a dev container; verify a release |
| [Commands](docs/commands.md) | Learn the commands of the binary, the reserved flags, the exit codes and the JSON |
| [Configuration](docs/configuration.md) | Know what `rigz` writes, and the variables that change a run |
| [Overlays](docs/overlays.md) | Keep what one person or one company needs in a repository of its own |
| [Security](docs/security.md) | Know the boundaries: root, downloads, overlays, agent sandboxes |
| [For agents](docs/for-agents.md) | Let a coding agent use `rigz` |
| [Prompt guide](docs/prompt-guide.md) | Know what to say to an agent that has the skills |
| [Migration](docs/migrate.md) | Move a machine from the old tool, `tz` |
| [Why rigz](docs/why.md) | Compare it with mise, chezmoi, Nix and Ansible |
| [FAQ](docs/faq.md) | Find a symptom and its fix |
| [Design](docs/design.md) | Change `rigz`: the architecture, the contract of a module, what is planned |

To build `rigz` and to contribute, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

MIT, see [LICENSE](LICENSE).
