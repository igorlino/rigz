# Why rigz

Most tools for a developer machine describe a state: these packages, these dotfiles.
`rigz` covers the other half too, the work that is a command and not a state: a health check that repairs, git with an isolated configuration, security audits, a coding agent in a sandbox.

## What it is for

- One code base for macOS and Linux; Windows is reached through WSL2.
- Modules that a developer can add, skip or replace without a fork.
- Private data and private modules that stay outside the public repository, in an [overlay](overlays.md).
- A first run that asks no question and saves the steps that need a person for the end.
- Output and exit codes that an agent can rely on.

## What it is not

- Native Windows without WSL.
- A generic configuration management system.
- A plugin registry, or a plugin API with versions.

`rigz` is at an early stage.
It was built for its author and a few developers, and it has opinions: Homebrew on both systems, zsh as the shell that it sets up, bash for the scripts of a module.

## Other tools

| Tool | Covers | Choose it when |
| --- | --- | --- |
| [mise](https://mise.jdx.dev/bootstrap.html) bootstrap | Packages for many managers, dotfiles, files, services, a plan and a status | A declared state is all you need |
| chezmoi | Dotfiles with templates for each system, Windows and WSL | Your need is dotfiles; it has no commands and no health check |
| Nix with home-manager and nix-darwin | A user and system state that can be reproduced | You want reproduction first, and need no Windows side and no desktop apps |
| [WinGet Configuration](https://learn.microsoft.com/windows/package-manager/configuration), DSC v3 | A declared setup of Windows | The machine is Windows only |
| Ansible | Everything | You have many machines and Python on each; it is slow for work at a prompt |
| Jarvy, isetup | Declared installs over the package managers of a system | A list of packages is enough; they have no model for extensions |
| A Brewfile and a dotfiles repository | Packages and files | The machine is one Mac and nothing needs a check |

None of them has the commands: agent launchers with a sandbox, security audits, git with 1Password signing, and a check that names its repair.
That half is the reason for `rigz`.
`rigz` works beside a dotfiles tool; it writes one marked block to `~/.zshrc` and leaves the rest of the file alone.

## What it costs

- Homebrew, also on Linux.
- `just` and `justz`, which the formula brings.
- Scripts in bash: a module is easy to read and to write, and no type system checks it.
  ShellCheck, a lint and the tests of each module stand in for one.
- One more tool between you and the package manager.

The decisions behind the design, and what was looked at and left out, are in [the design](design.md).
