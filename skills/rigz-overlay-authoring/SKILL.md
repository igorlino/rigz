---
name: rigz-overlay-authoring
description: >
  Use when creating, changing or reviewing an overlay of `rigz`: a repository with modules that
  `rigz` loads beside its own, for one person, one team or one company. Covers deciding whether a
  change belongs in `rigz`, in an overlay or in the local file of one machine; laying out the
  repository; a module with a command, a hook or an extension point; adding, replacing or leaving
  out entries of a curated list (apps, Brewfile lines, VS Code and Chrome extensions, MCP bundles,
  external skills); aliases and functions for the shell; a command name of its own such as `kit`;
  moving an old workstation repository into an overlay; a fault that `rigz module check` or
  `rigz module test` names; and giving an overlay to others. Do not use for running or
  troubleshooting `rigz` commands, or for an overlay that somebody else wrote and that is left out
  or "changed since approval" (use `rigz-cli`), for the style of a justfile (use
  `justfile-authoring`), or for a change to `rigz` itself.
compatibility: Needs `rigz` on PATH; `just` and `justz` 0.14.0 or newer for the justfile of the overlay.
metadata:
  author: rigz
  domain: workstation
  scope: optional
  version: "1.5.0"
---

# Overlay authoring for `rigz`

An overlay is a repository with the shape of `rigz`: `modules/<id>/module.json`, and beside it scripts and data.
`rigz` loads its modules after its own, once a person has approved them.
This file teaches where a change belongs and which mistakes cost time.
Checked on macOS with `rigz` 0.1.3 and `justz` 0.14.0; not run on WSL2.

Take every fact about this machine from `rigz` (`rigz module list -j`, `rigz overlay list`, `rigz help -j`), as the `rigz-cli` skill says.
If that skill is not installed, the same commands still answer.
These three change nothing on the machine; `rigz` only renews its own generated files in its state folder.

## First: does it need an overlay

| The wish | Where it goes |
| --- | --- |
| Leave one module out on this machine | Nowhere: `rigz module disable <id>` |
| Try one VS Code extension for some weeks | Nowhere: a grant for a time, [references/lists.md](references/lists.md#vs-code-allowed-for-good-or-for-a-time) |
| Of use to somebody without your accounts and hosts | `rigz` itself, as a change there. Not this skill |
| Names a host, an account, a team or a product of one company | The overlay of that company, whole |
| The apps, extensions and commands of one person | A personal overlay, private |
| Aliases, functions and completions for the shell | `shell/init.zsh` of a module, [references/modules.md](references/modules.md#code-for-the-shell). Never a line in `~/.zshrc` |
| A skill or an MCP server for the agents of a team | An entry of a list, [references/lists.md](references/lists.md#the-file) |
| A variant of what `rigz` does: another launch route, registry or git host | An extension point that the overlay owns, [references/modules.md](references/modules.md#extension-points) |
| A module that some people must not read | A second overlay. An overlay has no private part |

Never propose a fork of `rigz`: a fork is merged with every release, an overlay is loaded by it.
An overlay cannot change a script of `rigz` and cannot add an extension point.
When no point fits, say so and name the case; do not copy the script into the overlay.

## What only the person does

- `rigz overlay add`, also with `--dev`, and the new approval in `rigz overlay update` need a terminal and end with `3` without one.
  No flag answers.
  Build and check the folder, then hand over the exact command.
- Never write `~/.config/rigz/overlays.json` or a file below `~/.local/state/rigz` to get around this.
  The approval is what keeps changed code from running as the person.
- A new remote repository, a push and a tag are seen by others: ask first, and say whether the remote is private.
- When nobody answers, do everything up to the check, stop before the registration, and put the assumptions first in the result: the prefix, the kind of repository, the command name.

## The path

1. **Read the machine.**
   `rigz overlay list` shows what is registered; `rigz module list -j` shows the ids that are taken and the modules that own lists.
   Another overlay on this machine, such as a personal one, also changes what the list commands show, and other people do not have it.

2. **Choose one prefix** for every module id and every setting (`kit-`, `KIT_`), so that no id meets one of `rigz` or of another overlay.
   An id is the name of its folder.

3. **Lay out the repository.**

   ```text
   my-overlay/
     README.md             what it brings, and the tested version of rigz
     justfile              copy of assets/justfile
     config/commands.json  copy of assets/config/commands.json; "name" is the name of the overlay
     .github/workflows/check.yml   copy of assets/ci/check.yml, when the repository is on GitHub
     modules/
       kit-lists/         data only
       kit-gateway/       a command, a hook, a test
       kit-shell/         shell/init.zsh: aliases and functions
   ```

   Copy [assets/justfile](assets/justfile) and [assets/config/commands.json](assets/config/commands.json) as they are.
   They are for the author and for CI: nobody who uses the overlay runs them, and the justfile is never on the `PATH`.
   The folder need not be a git repository for the try-out; it must be one, with a tag, before others get it.

4. **One module per concern**, so that a person can disable it alone.
   Lists that belong together can share one data module.
   Write only the modules that the request needs: when a wanted entry is in the list of `rigz` already, or a key to leave out is not there, no data module is the right result, with the reason in the report.
   For a list, read [references/lists.md](references/lists.md) before the first entry.
   For a command, a hook, shell code, a setting or a test, read [references/modules.md](references/modules.md).

5. **Check.**
   `rigz module check <overlay folder>` reads the manifests, the data and the scripts of every module, and runs none; the `lint` recipe does the same, one module at a time.
   It must end with `0`; each fault names the file and the reason.
   Then `just check` in the folder, which adds the tests (`rigz module test <overlay folder>`).

6. **Hand over the try-out**, in this order, for the person to run:

   ```bash
   rigz overlay add --dev <overlay folder>   # asks; lists what the overlay brings
   rigz doctor <module id>                   # only for a module with hooks/check.sh
   rigz overlay names -c                     # only when the overlay asks for a command name
   <name>                                    # then read the help as a newcomer: the first page,
   <name>h <command>                         # and one command
   ```

   Tell them to read the list that `rigz overlay add` prints: a line they did not expect is a fault of the overlay.

7. **Give it to others** only from a tag of a git repository: [references/sharing.md](references/sharing.md).

## An overlay that people find their way in

An overlay that passes the check can still be one that nobody can use without asking its author.
The person at the prompt reads the help, not the `README.md`, and the help is the manifest.

- **Propose a command name when other people will use the overlay.**
  With a name they type one word and need not know which command is yours and which is of `rigz`.
  They get your groups before those of `rigz` on the first page, a command by its bare name, completion, and the nearest command for a wrong name: [references/modules.md](references/modules.md#a-command-name).
  For a personal overlay that only changes lists, propose none: it has no command to find, and the name needs `just` and `justz` on the machine.
- **Write the manifest as the help page that it is.**
  A `desc` starts with a verb and says what the command does to the machine, in the words of the person who uses it.
  A `label` of a group says whose commands these are.
  Give the first command that a newcomer runs an example, and every command that changes something a tag: [references/modules.md](references/modules.md#a-command).
- **Choose command names that `rigz` does not have.**
  The bare name is the one that people type, and a name of `rigz` takes it away: see the mistakes below.
  List the names that are taken before you choose: `rigz help -j` has the commands of the binary under `core`, and `rigz help -j <group>` the commands of one group.
- **Read the help before you hand over.**
  After the try-out, the first page, the page of your group and the page of one command are what a newcomer sees.
  The pages are files that `rigz` writes again after a change of the manifest: `rigz module check`, `rigz help`, the bare name and a bare group of the name do it.
  `<name>h <command>` runs no `rigz`, so read the page of a command after one of them.
  A `rigz` of 0.1.3 or older writes them only when it runs a command of a module: there, run `rigz overlay names` first.
  A page that needs a sentence from you to be understood needs a better `desc`.

## Mistakes that the check does not find

`rigz module check` finds a wrong key, a file without `uses`, a flag that no script reads, a reserved flag with another meaning, and a script that calls `uname` or `sudo`, writes a startup file or runs a download in a shell.
It does not find these.

- **A key that `rigz` already has.**
  An entry with the key of an entry of the list takes its place, whole, and no longer gets the changes of `rigz`.
  List the keys first (`rigz tool vscode -l`, `rigz tool chrome -l`, `rigz apps list`) and choose another key unless you mean to replace.
- **A `skip` with a typing mistake.**
  A key that the list does not have is one line of output when the list is read, and no fault.
  Run the list command after the change and read its first lines.
- **A command in a group of `rigz`.**
  Give the commands a group of their own.
  A later release of `rigz` with the same command name in that group disables your whole module.
- **A command with the name of a command of `rigz`.**
  With the name of a command in a group of `rigz`, such as `git`, the bare name is ambiguous under the command name, for your command and for that of `rigz`: both end with `2` and list the two.
  With the name of a command of the binary, such as `doctor`, the bare name runs that of `rigz`.
  The full form with the group still works.
  `<name> --which <command>` lists both commands for the first case, and says that the name is a recipe for the second.
- **A script rule that is met in the letter only.**
  The check reads one line at a time, so a startup file in a variable, or `sudo` in a string that is run later, passes.
  The rules stand all the same: [references/modules.md](references/modules.md#a-command).
- **An alias or a function that hides a program.**
  No check reads the names in `shell/init.zsh`, and the code runs in every new shell of every person who approved the overlay.
- **A hook that was never run twice.**
  `rigz doctor --fix` and a second `rigz setup` run `install` again; prove in a test that the second run changes nothing.
- **A secret in a private repository.**
  Private is not a vault.
  Keep a reference (`op://vault/item/field`) and read the value when the command runs; never pass it as an argument.
- **A value of one person in the repository.**
  It is a setting with a default in the overlay, and the person sets it in `~/.config/rigz/<prefix>.env`, such as `kit.env`.
- **`--dev` for other people.**
  With `--dev` every later change of the folder runs without a question.
  It is for the author on their own machine.
- **A test that is run by hand and calls `rigz <group> <command>`.**
  It then runs against the real home folder, or finds no overlay in a temporary one.
  Run tests with `rigz module test`, which gives each one a temporary home with the overlay in use: [references/modules.md](references/modules.md#tests).
- **An entry taken out, and "it is still installed".**
  What leaves a list stays installed until the person removes it: [references/lists.md](references/lists.md#when-an-entry-leaves).
- **The command name used in a script.**
  `kit` is `rigz` under another name, for typing.
  A script, a hint in a module and an agent call `rigz` with the full path.
- **Before a public push**: no file, test or commit names a private host, an account or a person.
  History counts: a name that was committed once is published with the push.

## References

| File | Read it when |
| --- | --- |
| [references/lists.md](references/lists.md) | Adding, replacing or leaving out an entry of a curated list, or asked why something is still installed or disabled |
| [references/modules.md](references/modules.md) | Writing a manifest, a command script, a hook, shell code, a setting, a test, an extension point, or a command name |
| [references/sharing.md](references/sharing.md) | Choosing the kind of repository, moving an old workstation repository into an overlay, releasing an overlay, or using more than one |
