# Installation

`rigz` is one binary for macOS and Linux, on Intel and ARM.
Windows is reached through WSL2: `rigz` runs inside the distribution.

| Machine | Start with |
| --- | --- |
| A Mac or a Linux that has Homebrew | [Homebrew](#homebrew) |
| A new Mac or a new Linux (a server, a container, WSL2) | [The bootstrap script](#the-bootstrap-script) |
| A new Windows | [Windows](#windows) |
| A dev container | [A dev container](#a-dev-container) |
| A machine where Homebrew must not manage `rigz` | [The binary of a release](#the-binary-of-a-release) |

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
v=0.3.0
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

The Feature also installs the coding agents.
`dc-claude`, `dc-codex`, `dc-agy` and `dc-copilot` on the host start one of them inside the container, and the sign-in of the agent stays in a volume of the container: see "The dev container tier" in [Security](security.md).

## The binary of a release

A release has one archive for each system: `darwin-arm64`, `darwin-amd64`, `linux-arm64` and `linux-amd64`.
The archive holds the binary, and the binary holds every module.

```sh
v=0.3.0
t=darwin-arm64
curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/rigz-$v-$t.tar.gz"
curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/rigz-$v-checksums.txt"
shasum -a 256 -c --ignore-missing "rigz-$v-checksums.txt"   # on Linux: sha256sum -c --ignore-missing
gh attestation verify "rigz-$v-$t.tar.gz" --repo igorlino/rigz
tar -xzf "rigz-$v-$t.tar.gz" rigz
install -m 755 rigz ~/.local/bin/rigz     # or another folder of your PATH that you own
rigz doctor core                          # names the tools that are missing
```

Nothing brings the tools that the formula brings: the scripts need bash 5 and `jq`, and the help pages and a command name of an overlay need `just` and `justz`.
Nothing updates this binary either: see [Update and remove](#update-and-remove).

## Verify a release

Each release has checksums and build provenance for the binary and both bootstrap scripts:

```sh
gh attestation verify <file> --repo igorlino/rigz
```

The Homebrew formula pins the hash of the archive.
Homebrew does not verify the provenance.

## Update and remove

How `rigz` is updated depends on how it was installed.
`command -v rigz` prints where it is: a path below the folder that `brew --prefix` prints is the one of Homebrew, and the bootstrap script installs with Homebrew too.

| To | With Homebrew | With the binary of a release |
| --- | --- | --- |
| Update `rigz` | `brew upgrade igorlino/tap/rigz` | Run the lines of [The binary of a release](#the-binary-of-a-release) with the new version; the file replaces the old one |
| Remove `rigz` | `brew uninstall rigz` | Delete the file |

A dev container gets a new `rigz` when it is built again: the Feature installs the newest release, or the one that its option names.

| To | Run |
| --- | --- |
| See the version | `rigz --version` |
| Update what the modules installed | `rigz update` |
| Remove what the modules installed and configured | `rigz setup --uninstall` |

With Homebrew, `rigz update` upgrades `rigz` too, because its module `apps` upgrades every formula; the run that does it ends under the old version.
The binary of a release is not upgraded by `rigz update`.

`rigz update` and `rigz doctor` end with a hint when a newer `rigz` exists, with the command or the page to get it.
The hint changes no exit code.
`rigz doctor` reads what Homebrew fetched last, so it can be behind, and it gives no hint for the binary of a release.
`RIGZ_UPDATE_CHECK=0` turns the hint off; with `-q` and in CI there is none.

Remove what the modules installed before you remove `rigz`: without the binary, nothing knows what they changed.

## From a checkout

To build `rigz` from its source, see [CONTRIBUTING.md](../CONTRIBUTING.md).
