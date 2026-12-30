# Getting started

From an installed `rigz` to a machine that is set up, in the order that changes the least first.
To install `rigz`, see [Installation](installation.md).

## 1. Look

`rigz doctor` runs the check of every module and changes nothing.

```text
$ rigz doctor tool
  ✅  tool-node        nvm and Node.js LTS are there
  ✅  tool-vscode      the code command, the settings and the curated extensions are there
  ✅  tool-chrome      Chrome and its extensions are reported
  ✅  tool-curl        curl verifies TLS with the trust of the system
  ✅  tool-eza         eza and its aliases are there
  ✅  tool-git         git signs and connects through the 1Password agent
  ✅  tool-go          Go and its bin folder on PATH are there
  ✅  tool-lazygit     lazygit, its alias and its pager are set
  ✅  tool-macos       the macOS developer defaults are reported
  ✅  tool-omz         Oh My Zsh, the prompt and the plugins are there
  ✅  tool-op          the 1Password CLI has its accounts
  ✅  tool-zoxide      zoxide and its shell hook are there

12 modules checked: 12 ok.
```

A word after the command names a module or a group: `rigz doctor tool` is the group `tool`, and `rigz doctor tool-git` is one module.
A check that failed names the command that repairs it.

## 2. See what is there

```sh
rigz                 # the commands of the binary, and the groups
rigz tool            # the commands of one group, with their flags
rigz tool git -h     # one command
rigz module list     # the modules, their hooks, and which are disabled and why
```

A module is one tool or one concern: `tool-git`, `tool-node`, `apps`, `sec-audit`.
Its commands are in a group: `rigz tool git`, `rigz apps list`, `rigz sec audit`.
A module for another system is listed as disabled, with the reason.

## 3. Leave out what you do not want

```sh
rigz module disable tool-omz    # stop loading the module; change nothing that is installed
rigz module enable tool-omz
```

A disabled module has no commands and no part in `setup`, `doctor` and `update`.
The choice is in `~/.config/rigz/config.json`.

## 4. Set up

```sh
rigz setup -n           # the hooks that setup would run, in their order
rigz setup tool-git     # one module
rigz setup              # every enabled module
```

`rigz setup` runs the install hook, then the configure hook, of each module.
It writes shims to `~/.local/bin` and one marked block to `~/.zshrc`; [Configuration](configuration.md) lists every place.
A second run is safe: a hook that finds its work done reports `ok`.

A step that only a person can do, such as a sign-in to 1Password or to the App Store, does not stop the run.
The summary names it with the command to run, and the run ends with exit code `3`.

## 5. Keep it right

```sh
rigz doctor          # after a change of the machine, or when something is odd
rigz doctor --fix    # install and configure each module whose check failed
rigz update          # upgrade what each module owns
```

`rigz doctor --fix` repairs only the modules that the check named.

## 6. Add what is yours

The apps, the editor extensions and the git identities of one person are never those of another.
An overlay is a folder, or a git repository, with modules of your own; `rigz` shows what it brings and registers it only after a yes at a terminal.

```sh
rigz overlay add ~/work/my-overlay
rigz overlay list
```

[Overlays](overlays.md) says what belongs in one and how to write it.

## Where to go next

| To | Read |
| --- | --- |
| Learn the flags and exit codes that every command shares | [Commands](commands.md) |
| Know what `rigz` writes on the machine | [Configuration](configuration.md) |
| Know what `rigz` does with root, downloads and overlays | [Security](security.md) |
| Let a coding agent use `rigz` | [For agents](for-agents.md) |
| Move a machine from `tz` | [Migration](migrate.md) |
