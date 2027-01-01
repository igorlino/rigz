# Configuration

What `rigz` writes on a machine, where it reads its settings, and the environment variables that change a run.

## Places

| Kind | Place | Holds |
| --- | --- | --- |
| Configuration | `~/.config/rigz/` | `config.json` (the local file), `overlays.json` (the registered overlays and what was approved), `overlays/` (their copies), and files that a module keeps for one person |
| State | `~/.local/state/rigz/` | The unpacked modules (`root/`), the generated files, the shell file of each module, the record of the data lists, the command names of the overlays, and kept copies of changed files (`changed/`) |
| Cache | `~/.cache/rigz/` | Downloads, each below its `sha256`, and what can be built again |

`XDG_CONFIG_HOME`, `XDG_STATE_HOME` and `XDG_CACHE_HOME` move these places.

Outside these folders, `rigz setup` writes two things:

| What | Where | How to know it |
| --- | --- | --- |
| Shims: `s-<agent>`, `sbx-<agent>`, `dc-<agent>`, and the command name of an overlay | `~/.local/bin` | A shim has the line `# managed by rigz` |
| One block with one line | `~/.zshrc` | The block is between `# >>> rigz (managed by rigz setup; do not edit) >>>` and `# <<< rigz <<<` |

`rigz` keeps a file that it did not write: a shim of another tool with the same name is reported, not replaced.
Some tool commands write a line of their own to the startup file, with a mark, and remove it by that mark.
Change none of these by hand; change the machine through a command.

## The local file

`~/.config/rigz/config.json` holds the choices of this machine.
`rigz module enable <id>` and `rigz module disable <id>` write it.

```json
{
  "schema": 1,
  "modules": {
    "disabled": ["tool-omz"]
  }
}
```

## The shell

The block in `~/.zshrc` evaluates `rigz shell init zsh`, which gives the shell the code of every enabled module: functions, aliases and completion.
No path is stored in the startup file, so an upgrade cannot leave a stale one.
A module whose shell file has a syntax error gets no line, and `rigz doctor` reports it.

`rigz` writes no line to a startup file of bash.
A person who works in bash adds `eval "$(rigz shell init bash)"`, which loads the completion only.

## The unpacked modules

The binary holds its modules.
On the first run of a version it unpacks them to `~/.local/state/rigz/root/`.
Before every run it compares the files with the hashes in the binary; a changed file is kept as a copy in `changed/`, restored and reported.

## Environment variables

Every variable that `rigz` reads starts with `RIGZ_`.

| Variable | Effect |
| --- | --- |
| `RIGZ_ROOT` | A checkout of the repository to run in place of the unpacked modules; `rigz` says so on each run |
| `RIGZ_NONINTERACTIVE=1` | Never ask, also at a terminal |
| `RIGZ_SHELL_SKIP` | Module ids whose shell code `rigz shell init` leaves out, for a shell that must start when a module is broken |
| `RIGZ_APPS_AUTOCLOSE=1` | `rigz update` quits a running app that has an upgrade pending, and opens it again after it |
| `RIGZ_APPS_REOPEN=0` | With `RIGZ_APPS_AUTOCLOSE=1`: leave the apps closed |
| `RIGZ_UPDATE_CHECK=0` | `rigz update` and `rigz doctor` do not look for a newer `rigz` |
| `NO_COLOR` | No colour in the output |

A variable of one command is in the help of that command.
An old `TZ_<NAME>` variable is still read, with a warning that names the new one: see [Migration](migrate.md).

## Secrets

Configuration holds references to secrets, never values: see "Secrets" in [Security](security.md).
