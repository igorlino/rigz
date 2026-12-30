# rigz (dev container Feature)

Installs the [`rigz`](https://github.com/igorlino/rigz) CLI in a dev container and sets up the shell, `git`, Node.js, the agent CLIs and the agent skills for the user of the container.

Name it in `devcontainer.json`, at its major version:

```json
{
  "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
  "features": {
    "ghcr.io/igorlino/rigz/rigz:0": {}
  }
}
```

`rigz tool devcontainer` checks the `devcontainer.json` of a repository, and with `-s` prints these lines.

## Options

| Option | Default | What it does |
| --- | --- | --- |
| `version` | `latest` | The release of `rigz` to install, such as `0.1.2`. The setup needs 0.1.2 or newer |
| `setup` | `true` | Runs the bootstrap and `rigz setup` while the image is built: Homebrew, then the modules. Without it only the binary is installed |
| `modules` | `core tool-git tool-omz tool-node ai-launchers ai-skills` | The modules or groups that `rigz setup` installs |
| `overlay` | none | An overlay for `rigz`: a folder in the container, or a git address. The build does not add it; see "An overlay" |

## What it does

1. It downloads the archive of the release, checks its `sha256` against the checksums of the release, and installs the binary to `/usr/local/bin/rigz`.
1. It gives the folder `/home/linuxbrew` to the user of the container, so that Homebrew installs without `sudo`.
1. It runs `rigz bootstrap` with the modules as that user.

The setup takes some minutes and adds Homebrew to the image.

## The user of the container

`rigz` does not run as root.
In an image whose user is root the Feature installs the binary, runs no setup, and prints what to add:

```json
{
  "features": { "ghcr.io/devcontainers/features/common-utils:2": {} },
  "remoteUser": "vscode"
}
```

## An overlay

An overlay brings modules that are not part of `rigz`, such as the tools of a company.
`rigz` shows what an overlay brings and asks before it runs any of it, and that approval is yours: no option gives it, and the build of an image has nobody to ask.

So the option `overlay` names the overlay and the build adds none.
Each time you attach, the container says the one command to run, until the overlay is there:

```sh
rigz overlay add <folder or git address> && rigz setup
```

- A folder is a path in the container, such as a folder of the workspace.
- A git address needs what `git` needs to read it: for a private repository, the credentials in the container.
- The value has letters, digits and `@ : / . _ + -` only.

## After the build

- `rigz doctor` reports the state.
  A name and an address for `git` are yours to give, so `tool-git` waits for you.
- Apps with a window and the modules of WSL2 are disabled in a container, each with its reason: `rigz module list`.
