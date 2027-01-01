---
name: rigz-cli
description: >
  Teaches coding agents how to use `rigz`, the CLI that sets up and maintains a developer machine on macOS, Linux and WSL2. Use when running,
  suggesting, or troubleshooting any `rigz` command (`rigz`, `rigz <group>`, `rigz <group> <cmd>`), or
  `tz`, its old name: checking or repairing the machine with `rigz doctor`, `rigz setup` and
  `rigz update`; git with an isolated config or a commit with `rigz tool git`; desktop apps with
  `rigz apps`; dependency, secret, permission and TLS audits or multi-repo scans with `rigz sec`;
  Git/SSH, Node, Go, 1Password and editor setup with `rigz tool`; launching Claude Code, Codex,
  Antigravity or Copilot in a sandbox or in the dev container of a project with `rigz ai` or the
  `s-*`/`sbx-*`/`dc-*` shims; Docker Sandbox
  microVMs with `rigz sbx`; modules and overlays with `rigz module` and `rigz overlay`; or moving a
  machine from the old tool with `rigz migrate`. Do not use for writing an overlay
  (use `rigz-overlay-authoring`), or for tasks that a repository defines in its own `justfile`.
metadata:
  author: rigz
  domain: workstation
  version: "2.2.1"
---

# `rigz` CLI Skill

`rigz` is one binary that runs the commands of small modules.
It works from any folder, in a terminal and without one.
This file teaches judgment; the facts (commands, flags, examples) come from `rigz` itself, because they differ by system and by the overlays of a machine.

## Find a command, never guess one

```bash
rigz                        # the commands and the groups of this machine
rigz help -j                # the same as JSON
rigz help -j <group>        # the commands of one group
rigz help -j <group> <cmd>  # one command: flags, examples, how to invoke it
rigz <group> <cmd> -h       # the same for a person
```

- Read `rigz help -j <group> <cmd>` before the first use of a command in a session. Do not take a flag from memory or from another command: the same letter means different things in two commands.
- A command that `rigz help -j` does not list does not exist on this machine. It may belong to another system (macOS, Linux or WSL2) or to an overlay that is not registered. Say so; do not look for a script to run by hand.
- Never run a script of a module directly, and never read one to learn the flags. A script needs the environment that `rigz` gives it.
- Always write the full path, `rigz <group> <cmd>`. `tz` is the old name: on a migrated machine it runs `rigz`, and a person may type a bare command name there (`tz git`), but write `rigz` and the full path.
- Prefix with `rtk` when RTK is active: `rtk rigz doctor`.

## Flags that mean the same everywhere

| Flag | Meaning |
| --- | --- |
| `-h`, `--help` | Help |
| `-n`, `--dry-run` | Print what would change, and change nothing |
| `-j`, `--json` | JSON on standard output; the log goes to standard error |
| `-y`, `--yes` | Do not ask |
| `-q`, `--quiet`, `-v`, `--verbose` | Less or more output |
| `-c`, `--check` | Report the state, and change nothing |

Use `-n` first when a command changes the machine and you are not sure what it touches.
Use `-j` when you read the result; do not parse the text for people.

## Exit codes

| Code | Meaning | What you do |
| --- | --- | --- |
| `0` | Done, or nothing to do | Go on |
| `1` | Failed | Read the output; it names the fix |
| `2` | Wrong usage | Read `rigz help -j <group> <cmd>` and correct the call |
| `3` | A person is needed | Stop and tell the user the exact command to run in a terminal. Do not retry, and do not look for a way around |
| `4` | Refused: the state does not allow it | Report the reason. Do not force it |
| `5` | Done, and a restart is needed | Tell the user what to restart |

Code `3` is the one that agents get wrong.
A sign-in (App Store, 1Password, Docker, an agent CLI), a password for `sudo`, a Touch ID prompt and the approval of an overlay need the person.
`rigz` never takes `--yes` for the approval of an overlay.

## Check, set up, update

```bash
rigz doctor              # the check of every module; changes nothing
rigz doctor -j tool      # the checks of one group, as JSON: each result has a status and, when it failed, the fix
rigz doctor tool-git     # one module
rigz setup -n            # what setup would do
rigz update -n           # what update would do
```

- Start a diagnosis with `rigz doctor -j`. Run the fix that a result names; do not invent one.
- When `rigz.outdated` is true in that JSON, a failure may be fixed in the newer `rigz` already. Tell the user and offer `rigz.fix` before you look for the cause; it changes the machine, so ask first.
- `rigz doctor --fix`, `rigz setup` and `rigz update` change the machine: installs, the startup file, the shims. Run them only when the user asked for that change, and name what will happen first (`-n`).
- A word after the command limits the run to a module or a group. Prefer the smallest scope that answers the question.
- Never run `rigz` with `sudo`. It asks for the password itself, for the one command that needs it.

## Choosing an agent sandbox

| Need | Use |
| --- | --- |
| Daily work in a trusted repository | `s-claude`, `s-codex`, `s-agy`, `s-copilot` (the sandbox of the system) |
| A sibling repository that must stay read-only | `-d ../lib:ro` with `s-claude` or `s-codex`; for Antigravity or Copilot use `sbx-agy` or `sbx-copilot`, because their own sandboxes do not enforce `:ro` |
| Untrusted code, a run without a person, a limit on the network | `sbx-<agent>` or `rigz sbx run -a <agent>` (a Docker Sandbox microVM) |
| The toolchain of a project that has a `devcontainer.json`, in a trusted repository | `dc-claude`, `dc-codex`, `dc-agy`, `dc-copilot` (the agent runs inside the dev container; it is not a sandbox) |
| Credentials that must not enter the VM | `rigz sbx setup`, then `rigz sbx run -a <agent> -H` |

- `rigz ai <agent>` without a flag opens the usage page in a browser. To start the agent use `-r`, `-s <mode>` or a shim.
- When in doubt, choose the stronger tier. A lower tier is a decision of the user.
- Stay in the repository that the agent must work on: the sandbox mounts the current folder.
- `dc-<agent>` needs a person once: the sign-in happens inside the container. Without a terminal and without a sign-in it ends with `3`; tell the user to run it in a terminal. Exit `4` with "made without the Feature" asks for `--rebuild`, which removes the container: ask the user first.

## Rules for every call

- **Single-quote free text**: commit messages, regular expressions and `op://` references go in `'...'`. Double quotes that hold `!` fail in an interactive zsh.
- **Pass flags directly**, without `--`: `rigz tool git -x commit -m 'fix: the message'`. The only `--` is before a command that `rigz` wraps, as in `rigz tool op -e ... -- <cmd>`.
- **Never print a secret**, and never put one in an argument. Check an `op://` reference with `rigz tool op -V`, which prints only the length and the account.
- **Run from the target repository** for `rigz tool git`, `rigz sec audit`, `rigz sec fleet`, `rigz ai <agent> -r` and `rigz sbx run`.
- **Do not edit what `rigz` wrote**: the block between its two marks in `~/.zshrc`, the shims in `~/.local/bin`, the files below `~/.local/state/rigz`. Change the machine through a command.

## Modules and overlays

```bash
rigz module list       # the modules, their hooks, and which are disabled and why
rigz overlay list      # the registered overlays and their state
rigz overlay names -c  # check the command names that overlays ask for; writes nothing
```

- A module is one tool or one concern; `rigz module disable <id>` leaves it out on this machine.
- An overlay adds modules that are not part of `rigz`, for one person or one company. Only a person registers one (`rigz overlay add`), after reading what it brings. If an overlay is "changed since approval", tell the user to run `rigz overlay update <name>`; do not edit its files to make the message go away.
- An overlay can have a command name of its own, such as `kit`. It is `rigz` under another name: `kit tool git` and `rigz tool git` are one program with the same flags and exit codes. In a script or as an agent, call `rigz`.
- To write or change an overlay or a module of one, use the `rigz-overlay-authoring` skill (`rigz ai skills -i -s rigz-overlay-authoring` installs it), and check the result with `rigz module check <folder>` and `rigz module test <folder>`.
  For a module of `rigz` itself, read `AGENTS.md` and `docs/design.md` of the `rigz` repository.

## From the old tool

`rigz migrate -n` lists what the old tool (`tz`) left on a machine and what a migration would do; it changes nothing.
`rigz migrate` copies the old configuration and state, replaces the old lines in `~/.zshrc` and the old shims, and deletes nothing.
It asks first, so the user runs it.
An old `TZ_*` variable is still read, with a warning that names the new `RIGZ_*` name.

## Group references

Load only the file of the group in use. Each one explains choices and traps; take the flags from `rigz help -j`.

| Group | Reference |
| --- | --- |
| `rigz apps`: desktop apps and the Brewfile | [references/apps.md](references/apps.md) |
| `rigz tool`: Git/SSH, Node, Go, 1Password, Markdown lint, phone backup, shell, editors | [references/tool.md](references/tool.md) |
| `rigz ai` and `rigz sbx`: agent launch, sandboxes, RTK, skills, MCP bundles, microVMs | [references/ai-sbx.md](references/ai-sbx.md) |
| `rigz sec`: security audits, CA distrust, fleet scans | [references/sec.md](references/sec.md) |
