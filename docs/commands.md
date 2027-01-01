# Commands

`rigz <group> <command>` runs a command of a module; a few commands belong to the binary itself.
The commands of a machine depend on its system and its overlays, so `rigz` itself is the reference:

```sh
rigz                        # the commands of the binary, and the groups
rigz <group>                # the commands of one group, with their flags
rigz <group> <cmd> -h       # one command
rigz help <group> <cmd>     # the same with examples
rigz help -j                # as JSON, for a tool or an agent
```

This page holds what every command shares.

## Commands of the binary

| Command | What it does | Changes the machine |
| --- | --- | --- |
| `rigz doctor [module or group ...]` | Runs the check of each module | No; with `--fix` it installs and configures each module whose check failed |
| `rigz setup [module or group ...]` | Runs the install hook, then the configure hook, of each module | Yes; `-n` names the hooks and runs none |
| `rigz update [module or group ...]` | Runs the update hook of each module | Yes; `-n` names the hooks and runs none |
| `rigz setup --uninstall` | Removes what the modules installed and configured | Yes |
| `rigz module list` | Lists the modules, their hooks and their state | No |
| `rigz module enable <id>`, `disable <id>` | Loads a module again, or stops loading it | Only the local file |
| `rigz module remove <id>` | Runs the uninstall hook of a module, then disables it | Yes; `-n` prints what would change |
| `rigz module check <folder>` | Checks a module, or every module of an overlay: the manifest, the scripts, the data and the lints | No |
| `rigz module test <folder>` | Runs the tests of a module of an overlay, each in a temporary home folder | No |
| `rigz overlay add`, `list`, `update`, `remove`, `names` | Manages the overlays: see [Overlays](overlays.md) | `add` and a new approval need a person at a terminal |
| `rigz pkg list`, `fetch <id>`, `version <id>` | Lists the pinned downloads, or fetches one and checks its `sha256` | `fetch` writes to the cache |
| `rigz shell init zsh`, `bash` | Prints what the startup file of the shell evaluates | No |
| `rigz bootstrap` | Prepares a new machine: see [Installation](installation.md) | Yes; `-n` prints each step |
| `rigz migrate` | Moves a machine from the old tool: see [Migration](migrate.md) | Yes; `-n` prints the items |
| `rigz help` | Shows the commands, a group or one command with its examples; needs `justz` | No |

## Groups

| Group | Holds |
| --- | --- |
| `rigz tool` | Developer tools and runtimes: git with 1Password signing, Node.js, Go, VS Code, Chrome, the shell, and more |
| `rigz apps` | Desktop apps from a catalog, and the Brewfile |
| `rigz sec` | Security audits of dependencies, secrets, permissions and TLS; scans of many repositories |
| `rigz ai` | Launchers for coding agents with a sandbox, agent skills, MCP bundles |
| `rigz sbx` | Docker Sandbox microVMs for an agent |

An overlay can add commands to a group, and groups of its own.

## Reserved flags

A flag in this table means the same in every command that has it.
No module can give one of these letters or names another meaning.

| Flag | Meaning |
| --- | --- |
| `-h`, `--help` | Help for the command |
| `-n`, `--dry-run` | Print what would change; change nothing |
| `-j`, `--json` | Print JSON |
| `-y`, `--yes` | Answer yes to each confirmation |
| `-q`, `--quiet` | Print failures and the result only |
| `-v`, `--verbose` | Print more |
| `-c`, `--check` | Report state; change nothing |

Every other letter belongs to its command: the same letter means different things in two commands.
Output honours `NO_COLOR`.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Done, or nothing to do |
| `1` | Failed |
| `2` | Wrong usage: unknown command, unknown flag, disabled command |
| `3` | A person is needed: a sign-in, a terminal, a confirmation |
| `4` | Refused, the state does not allow it: an app is running, a device is missing, a module that the chosen path uses is not enabled |
| `5` | Done, and a restart is needed before the result is in effect |

A run of `setup`, `doctor` or `update` ends with `1` when a hook failed, else `3` when a step waits for a person, else `5` when a restart is needed, else `0`.

## JSON

`rigz doctor -j`, `rigz setup -j` and `rigz update -j` print one document; what the hooks print goes to standard error.

```json
{
  "schema": 1,
  "command": "doctor",
  "results": [
    {
      "module": "core",
      "hook": "check",
      "status": "ok",
      "message": "the core tools, rigz and its startup block are in place",
      "seconds": 0.369
    }
  ],
  "exit": 0
}
```

A `status` is one of `ok`, `changed`, `failed`, `needs-person`, `needs-restart` and `skipped`.
A result that failed has the command that repairs it in `fix`.
The texts of a result are cleaned for a terminal: a character that a terminal would act on is `�`.
A command of a module has `-j` when it reports something; `rigz <group>` shows which.

`rigz doctor -j` and `rigz update -j` add the field `rigz` when they looked for a newer `rigz`.

| Key of `rigz` | Meaning |
| --- | --- |
| `version` | The version that ran |
| `latest` | The newest version, when it is known |
| `outdated` | `true` when `latest` can be installed now |
| `fix` | How to get it, when `outdated` is `true` |
| `installed` | A newer version that is installed already; the next command runs it |
| `error` | Why `rigz` could not look; `latest` can then be an older answer |

## Without a terminal

With no terminal, or with `RIGZ_NONINTERACTIVE=1`, `rigz` never asks.
A step that needs a person then ends with `3` and changes nothing.
The approval of an overlay has no flag that answers for the person.

## A command that cannot run

`rigz` answers with exit code `2` and the reason:

| Case | What `rigz` prints |
| --- | --- |
| A command of a disabled module | The reason, and the command that enables the module |
| A command for another system | The systems that it runs on |
| An unknown command | That it is unknown, and how to see the usage |
