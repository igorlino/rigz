# rigz

`rigz` sets up and maintains a developer machine on macOS and WSL2.
One Go binary runs the commands of small modules; a private overlay adds what one person or one company needs.

Every command is in a module, the binary holds the modules, and `rigz setup`, `rigz doctor` and `rigz update` run the hooks of the modules.
The binary also reads the app catalog and runs the `apps` group, and every file that a script downloads is pinned with a version and a `sha256`.
An overlay adds modules that are not part of `rigz`, and four extension points let one replace how an agent starts, the sandbox kit, the host of the fleet scan and the credential files of a private registry.
`rigz migrate` moves a machine from the old tool (`tz`), and `skills/rigz-cli/` is the skill for coding agents.
`skills/rigz-overlay-authoring/` is a second, optional skill for writing an overlay (`rigz ai skills -i -s rigz-overlay-authoring`).
[docs/design.md](docs/design.md) is the design, with the state of the implementation near its end.
[docs/overlays.md](docs/overlays.md) says how to keep what one person or one company needs in a repository of its own.

## Install

```sh
brew trust --formula igorlino/tap/rigz    # Homebrew trusts one formula of a tap, never the whole tap
brew install igorlino/tap/rigz
rigz setup -n                             # what setup would do
rigz setup
```

A new Mac or a new Linux (a server, a container, WSL2) without Homebrew starts with the bootstrap script of a release.
Check the file before you run it:

```sh
v=0.1.3
curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/bootstrap.sh"
curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/rigz-$v-checksums.txt"
shasum -a 256 -c --ignore-missing "rigz-$v-checksums.txt"   # on Linux: sha256sum -c --ignore-missing
/bin/bash bootstrap.sh -n                 # what it would do
/bin/bash bootstrap.sh
```

A new Windows starts with `bootstrap.ps1` of a release, in an elevated PowerShell: it enables WSL2, installs Ubuntu, and ends with the lines above for the inside of Ubuntu.
`bootstrap.ps1 -Plan` prints what it would do and changes nothing.

A dev container gets `rigz` from the Feature `ghcr.io/igorlino/rigz/rigz`; its options are in [`features/src/rigz`](features/src/rigz/README.md).

Each release has build provenance: `gh attestation verify <file> --repo igorlino/rigz`.

## Build

The build needs Go, [`just`](https://github.com/casey/just), [`justz`](https://github.com/igorlino/justz), `rumdl` and ShellCheck.
A bare `just` shows the recipes, and `just help <recipe>` what one does and needs.

```sh
just build        # writes ./rigz
./rigz --version
just ci           # everything CI runs
```

## Run

The binary holds its modules.
On the first run of a version it unpacks them to `~/.local/state/rigz/root/`, and before every run it compares them with itself.

```sh
./rigz                    # the usage, the commands and the groups
./rigz tool               # the commands of one group
./rigz tool git -h        # one command
./rigz help tool git      # the same with examples; needs justz
./rigz shell init zsh     # what the startup file of zsh evaluates
./rigz shell init bash    # the same for bash: the completion only
./rigz module list        # the modules, and which hooks each has
./rigz doctor tool        # the checks of one group; changes nothing
./rigz doctor -j          # every check, as JSON
```

`rigz setup`, `rigz doctor` and `rigz update` call each enabled module in the order of what it requires.
A word after the command names a module or a group.
The run ends with `1` when a hook failed, else `3` when a step waits for a person, else `5` when a restart is needed.
A script never calls `sudo`: `rigz` runs the one command that needs root, and asks for the password once per run.

An overlay is a folder with `modules/<id>/`, for what one person or one company needs.
`rigz` shows what it brings and registers it only after a yes at a terminal; a changed overlay is left out until it is approved again.

```sh
./rigz overlay add ~/work/my-overlay    # a copy, pinned by its hash
./rigz overlay list
./rigz overlay update my-overlay        # after a change of the folder
./rigz module check ~/work/my-overlay   # the manifests, the scripts and the lints
./rigz module test ~/work/my-overlay    # its tests, each in a temporary home folder
```

A machine that has the old tool:

```sh
./rigz migrate -n    # what the migration would do; changes nothing
./rigz migrate       # copies the configuration and the state, replaces the old startup lines and shims, deletes nothing
```

To work on a module, set `RIGZ_ROOT` to the checkout.
`rigz` then runs the files of the checkout, and says so on each run.

```sh
export RIGZ_ROOT="$PWD"
```

`rigz setup` writes shims to `~/.local/bin` and one block to `~/.zshrc`.
It keeps a file that it did not write, so on a machine with the old tools it reports their shims and changes none.
Do not run it there until `rigz migrate` exists.

## Licence

MIT, see [LICENSE](LICENSE).
