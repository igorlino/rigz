# FAQ and troubleshooting

A symptom, its reason and what to do.

## Install

### Homebrew refuses the formula

Homebrew installs a formula of a tap only after you trust it.
Trust the one formula, never the whole tap:

```sh
brew trust --formula igorlino/tap/rigz
brew install igorlino/tap/rigz
```

### `rigz: do not run rigz as root or with sudo`

`rigz` does not run as root.
Run it as yourself: it asks for the password, for the one command that needs it.
In a container whose user is root, give the container a user; the dev container Feature says how.

## Commands

### `rigz: tool tmp runs on linux only, and this system is macos`

The command belongs to a module for another system.
`rigz module list` shows such a module as disabled, with the reason.

### `rigz: the full help needs justz, which is not on PATH`

`rigz help` with examples, and the help of one command through `rigz help`, come from `justz`.
The message names the two lines that install it.
`rigz`, `rigz <group>` and `rigz <group> <cmd> -h` work without it.

### A command that I read about does not exist

The commands of a machine depend on its system and its overlays.
`rigz` and `rigz <group>` list what this machine has.

## Setup

### `... was not written by rigz, so it is kept`

A file in `~/.local/bin` has the name of a shim, and `rigz` did not write it.
`rigz` never writes over such a file.
Move or delete it, then run `rigz setup`.

### The run ended with exit code 3

A step waits for a person: a sign-in to 1Password or to the App Store, a name for git.
The summary names each step with the command to run.
Do the step, then run the command again.

### What does `rigz setup -n` leave out

It names each hook that a setup would run, in order, and runs none.
It does not say what a hook would install.
`rigz apps install -n` previews the apps.

### A new shell is slow or fails to start

Leave the shell code of one module out for this shell, then look:

```sh
RIGZ_SHELL_SKIP=tool-omz zsh
rigz doctor
```

## Overlays

### An overlay is "changed since approval"

The approval of an overlay is for a content.
Files of the overlay differ from what you approved, so `rigz` leaves the overlay out.
Look at the difference and approve it:

```sh
rigz overlay update <name>
```

Do not edit the copy below `~/.config/rigz/overlays/` to make the message go away.

### `rigz overlay add` ends with exit code 3

It ran without a terminal.
Only a person registers an overlay, after reading what it brings; no flag answers for the person.

## Development

### `rigz` says on each run that it uses a checkout

`RIGZ_ROOT` names a checkout of the repository, so `rigz` runs the files of that folder and not the ones in the binary.
Unset the variable to go back.
