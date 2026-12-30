# Installation

`rigz` is one binary for macOS and Linux, on Intel and ARM.
Windows is reached through WSL2: `rigz` runs inside the distribution.

| Machine | Start with |
| --- | --- |
| A Mac or a Linux that has Homebrew | [Homebrew](#homebrew) |
| A new Mac or a new Linux (a server, a container, WSL2) | [The bootstrap script](#the-bootstrap-script) |
| A new Windows | [Windows](#windows) |
| A dev container | [A dev container](#a-dev-container) |

`rigz` does not run as root.
Never start it with `sudo`: it asks for the password itself, for the one command that needs it.

## Homebrew

```sh
brew trust --formula igorlino/tap/rigz    # Homebrew trusts one formula of a tap, never the whole tap
brew install igorlino/tap/rigz
rigz doctor                               # the state of the machine; changes nothing
```

The formula brings [`just`](https://github.com/casey/just), [`justz`](https://github.com/igorlino/justz), `jq` and bash 5.
`rigz setup -n` then names what a setup would run, and `rigz setup` runs it: see [Getting started](getting-started.md).

## The bootstrap script

A machine without Homebrew starts with the bootstrap script of a release.
It installs what Homebrew needs, Homebrew, the command-line tools that `rigz` needs, `rigz` itself, and then runs `rigz setup`.
Check the file before you run it:

```sh
v=0.1.3
curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/bootstrap.sh"
curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/rigz-$v-checksums.txt"
shasum -a 256 -c --ignore-missing "rigz-$v-checksums.txt"   # on Linux: sha256sum -c --ignore-missing
/bin/bash bootstrap.sh -n                 # what it would do
/bin/bash bootstrap.sh
```

| Flag | What it does |
| --- | --- |
| `-n`, `--dry-run` | Prints each step and runs none |
| `-b`, `--bundle` | Also installs everything in the Brewfile of this system |
| `-o`, `--overlay <folder or git address>` | Adds this [overlay](overlays.md) before `rigz setup`; `rigz` shows what it brings and asks once |

A word after the flags limits the last step to one module or to the modules of a group: `bootstrap.sh core tool-git ai-skills`.
The script runs on the bash 3.2 of a new Mac.
The steps that need a person (a dialog, a password, a sign-in) are listed at its end.

## Windows

A new Windows starts with `bootstrap.ps1` of a release, in an elevated PowerShell.
It enables WSL2, installs Ubuntu, installs `gsudo` and Windows Terminal, and ends with the lines of [the bootstrap script](#the-bootstrap-script) for the inside of Ubuntu.
It needs Administrator rights and registers a resume after the restart.

`bootstrap.ps1 -Plan` prints what it would do, changes nothing, and needs no elevation.

## A dev container

A dev container gets `rigz` from the Feature `ghcr.io/igorlino/rigz/rigz`:

```json
{
  "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
  "features": {
    "ghcr.io/igorlino/rigz/rigz:0": {}
  }
}
```

`rigz tool devcontainer` checks the `devcontainer.json` of a repository, and with `-s` prints these lines.
The options of the Feature are in [its README](../features/src/rigz/README.md).

## Verify a release

Each release has checksums and build provenance for the binary and both bootstrap scripts:

```sh
gh attestation verify <file> --repo igorlino/rigz
```

The Homebrew formula pins the hash of the archive.
Homebrew does not verify the provenance.

## Update and remove

| To | Run |
| --- | --- |
| Update `rigz` | `brew upgrade igorlino/tap/rigz` |
| Update what the modules installed | `rigz update` |
| Remove what the modules installed and configured | `rigz setup --uninstall` |
| Remove `rigz` | `brew uninstall rigz` |

`rigz update` does not upgrade `rigz` itself; Homebrew does.

## From a checkout

To build `rigz` from its source, see [CONTRIBUTING.md](../CONTRIBUTING.md).
