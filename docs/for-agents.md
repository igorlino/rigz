# For agents

What a coding agent can rely on when it runs `rigz`, and the two skills that teach it.
An agent that has the `rigz-cli` skill needs no other page.

## The contract

| Rule | Where it is stated |
| --- | --- |
| Six exit codes, the same for every command | "Exit codes" in [Commands](commands.md) |
| Seven reserved flags, the same in every command that has them | "Reserved flags" in [Commands](commands.md) |
| `-j` prints JSON on standard output; the log goes to standard error | "JSON" in [Commands](commands.md) |
| Without a terminal `rigz` never asks; a step that needs a person ends with `3` | "Without a terminal" in [Commands](commands.md) |
| The approval of an overlay needs a person; no flag gives it | "Overlays" in [Security](security.md) |

## Find a command

The commands of a machine depend on its system and its overlays.
Facts come from `rigz` at run time, not from a document:

```sh
rigz help -j                # the commands of the binary, the groups, and the command names of overlays
rigz help -j <group>        # the commands of one group
rigz help -j <group> <cmd>  # one command: its arguments, its examples, how to invoke it
```

A command that `rigz help -j` does not list does not exist on this machine.
An agent never runs a script of a module directly: a script needs the environment that `rigz` gives it.

## Diagnose and repair

```sh
rigz doctor -j              # every check; changes nothing
rigz doctor -j tool-git     # one module
```

Each result has a `status` and a `message`, and a result that failed has a `fix` command.
An agent runs the fix that a result names, and invents none.
`rigz doctor --fix`, `rigz setup` and `rigz update` change the machine; an agent runs them when the user asked for that change.

## What an agent must leave to a person

Exit code `3` means that a person is needed: a sign-in, a password, a Touch ID prompt, the approval of an overlay.
The agent stops and gives the user the exact command to run in a terminal.
It does not retry, and it does not look for a way around.

## The safety of a run

The reserved flags and `--yes` guard against accidents.
They are not a boundary; the sandbox and the permissions of the agent harness are.
`rigz ai <agent>` and the `s-<agent>`, `sbx-<agent>` and `dc-<agent>` shims start an agent in a sandbox or in the dev container of a project: see "Agent sandboxes" in [Security](security.md).

## The skills

| Skill | For | Install |
| --- | --- | --- |
| [`rigz-cli`](../skills/rigz-cli/SKILL.md) | An agent that runs `rigz` | `rigz ai skills -i` |
| [`rigz-overlay-authoring`](../skills/rigz-overlay-authoring/SKILL.md) | An agent that writes or changes an overlay | `rigz ai skills -i -s rigz-overlay-authoring` |

[The prompt guide](prompt-guide.md) has the requests to copy.

A skill teaches judgment: how to find a command, which sandbox to choose, which steps need a person, how to quote free text.
It holds no list of flags; a test fails when a skill names a command or a flag that no manifest declares.

The scenarios in [`evals/`](../evals/README.md) test that judgment.
An agent mistake with `rigz` becomes a scenario and a correction of the skill in one change.
