# Modules: manifest, command, hook, setting, test

`rigz` prints no schema of a manifest, so the facts an author needs are here.
The whole contract is in the design document of `rigz`: <https://github.com/igorlino/rigz/blob/main/docs/design.md>.
When this file and `rigz module check` disagree, the check is right.

## Contents

- [The manifest](#the-manifest)
- [A command](#a-command)
- [Hooks](#hooks)
- [Code for the shell](#code-for-the-shell)
- [Settings and secrets](#settings-and-secrets)
- [Tests](#tests)
- [A command name](#a-command-name)
- [Extension points](#extension-points)
- [In place of a module of rigz](#in-place-of-a-module-of-rigz)

## The manifest

`modules/<id>/module.json`.
Only `id` is needed.

| Key | Meaning |
| --- | --- |
| `id` | The name of the folder. Small letters, digits and dashes, with the prefix of the overlay |
| `groups` | The commands, by group: `groups.<group>.commands.<command>` |
| `requires` | Ids of modules that this one needs. A missing one disables the module |
| `uses` | Ids that one path of a command needs, and the owners of the lists that `data/` changes |
| `os` | `macos` or `linux`, when the module is for one system |
| `host` | `desktop` for a module that needs a screen, `windows` for one that needs the Windows host of WSL2 |
| `extends` | Ids of the extension points that the module claims |
| `provides` | Ids of modules of `rigz` that this module stands in for |
| `cli` | In one module of the overlay: the command name that the overlay asks for |
| `sudoHooks` | The hooks that can run a command as root; `[]` when only a command does, so that a run asks for no password. Without it, every hook of a module with a `needs-sudo` command |
| `dryRun`, `timeout` | Properties of hooks: which keep the promise of `--dry-run`, and a time limit in seconds |

- A key that the schema does not know is a fault in `rigz module check`.
  There is no `settings` key and no `hooks` key: a hook is found by its file.
- `lists`, `name` and `tiers` are for modules of `rigz` only.
- JSON has no comments; a note for a reader goes in `detail` of a command.

## A command

```json
{
  "id": "kit-gateway",
  "groups": {
    "net": {
      "label": "Tools of the team",
      "commands": {
        "status": {
          "desc": "Print the host of the gateway",
          "args": [
            { "name": "-h, --help", "desc": "Show help" },
            { "name": "-j, --json", "desc": "Print JSON" }
          ],
          "tags": ["read-only"]
        }
      }
    }
  }
}
```

A command needs `desc`.
It can have `args`, `detail` (a longer text for the help of the command), `os`, `host`, `requires`, `uses` and `tags`.
Examples are a list of the group, beside `commands`: `"examples": [{ "cmd": "just net status -j", "desc": "The host as JSON" }]`.
Write `just <group> <command>` in `cmd`; the help prints it as a call of `rigz`.
The tags are `read-only`, `idempotent`, `destructive`, `asks-first`, `needs-sudo`, `needs-terminal`, `long-running` and `needs-restart`; an agent reads them to decide what is safe to run.

The entry script is `modules/<id>/<command>.sh`, with the executable bit; a part for one system is `<command>.<os>.sh`.

```bash
#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this command through rigz}"
# shellcheck source=lib/require-bash.sh
source "$RIGZ_LIB/require-bash.sh"

# modules/kit-gateway/status.sh
# Print the host of the gateway.
```

- Give the group a `label`: the first page of the help prints it.
  Use a group of your own, never one of `rigz`.
- Every flag in `args` must be read by the script, and the check fails on one that is not.
- The reserved flags keep their meaning in every command: `-h` help, `-n` dry run, `-j` JSON, `-y` yes, `-q` quiet, `-v` verbose, `-c` check.
  The check fails on `-n, --name`.
- The exit codes are those of `rigz`: `0` done, `1` failed, `2` wrong usage, `3` a person is needed, `4` refused, `5` a restart is needed.
  A command that needs a sign-in or a password ends with `3` and prints the command for the person; it does not wait for input that nobody gives.
- A script gets `RIGZ_ROOT`, `RIGZ_LIB`, `RIGZ_MODULE_DIR`, `RIGZ_DATA_DIR` and `RIGZ_STATE_DIR` from `rigz`.
  It never computes a path from its own place, and it never reads a file of another module by a path: it names that module in `requires` or `uses` and asks `module_dir <id>` (in `$RIGZ_LIB/engine.sh`).
- Four rules for a script, which `rigz module check` holds line by line: no `uname` (the manifest says the system, in `os` and `<command>.<os>.sh`); no write to a startup file such as `~/.zshrc`; no download that runs in a shell; no `sudo` (a command with the tag `needs-sudo` calls `run_elevated` of `$RIGZ_LIB/engine.sh`).
  The check finds the plain case only, and does not read `tests/`.
  One justified case gets `# idiom-ok: <rule>` at the end of its line, with the reason; the fault names the rule.
- A hint that the script prints names `rigz <group> <command>`, not a path of a script.

## Hooks

A hook is the file `hooks/<hook>.sh`.
`rigz setup`, `rigz doctor` and `rigz update` call every enabled module through the same five.

| Hook | Called by | Meaning |
| --- | --- | --- |
| `check` | `rigz doctor` | Report the state; change nothing. 30 seconds at most |
| `install` | `rigz setup`, `rigz doctor --fix` | Bring the module to a working state |
| `configure` | The same two, after `install` | Configuration for the person |
| `update` | `rigz update` | Upgrade what the module owns |
| `uninstall` | `rigz module remove`, `rigz overlay remove` | Remove what the module installed and configured |

```bash
#!/usr/bin/env bash
set -euo pipefail
: "${RIGZ_LIB:?run this hook through rigz}"
# shellcheck source=lib/engine.sh
source "$RIGZ_LIB/engine.sh"

hook_run "the gateway has a host" "the gateway has no host" "rigz net status" \
    "$BASH" "$RIGZ_MODULE_DIR/status.sh"
```

- A hook reports through the library: `hook_run <ok text> <failed text> <fix> <program> [args...]` runs a program and reports by its exit code, and `hook_exit <status> <text> [fix]` ends the hook with `ok`, `changed`, `failed`, `needs-person` or `needs-restart`.
  What a hook prints is a log; `rigz` reads only the report.
- The fix is a command that the person can run, and `rigz doctor` prints it.
- A hook is safe to run twice: the second `install` reports `ok` and changes nothing.
- Write an `uninstall` for every `install`.
  Without it, removing the overlay leaves what it installed.
- A hook that keeps the promise of `--dry-run` (it reads `RIGZ_DRY_RUN`, prints what it would do and changes nothing) is named in `dryRun` of the manifest.
  A hook that is not named there does not run under `--dry-run`.
- `rigz doctor <module id>` runs the `check` hook; for a module without one it checks nothing and ends with `0`.
- Each hook is a line in what `rigz overlay add` shows the person, and a new hook needs a new approval.
  Add one when the module has a state to bring about, not for a command that the person could run.

## Code for the shell

Aliases, functions, completions and the start lines of a tool are the file `shell/init.zsh` of a module.
No key of the manifest names it, and a module can be this file and a manifest with an `id` alone.

```zsh
# What the overlay adds to an interactive zsh. Quick, and safe to run twice.
alias gw='rigz net status'
kit-cd() { cd "${KIT_HOME:-$HOME/work/kit}" }
if (( $+commands[kit-client] )); then
    eval "$(kit-client completion zsh)"
fi
```

- `rigz` gives the file to every new shell of the person, through its one block in `~/.zshrc`.
  The overlay never writes a startup file, and holds no path of the repository in one.
- It runs at the start of every shell: no network, no prompt, no output, and nothing slow.
  Guard a line that needs a program with `(( $+commands[<program>] ))`, so that a machine without it starts clean.
  `rigz shell init zsh --time` prints how long each module takes.
- `rigz module check` fails on a file that zsh cannot parse.
  On a machine, such a file is left out with one comment line, and the shell still starts; `RIGZ_SHELL_SKIP=<id>` leaves a module out by hand.
- No check reads the names.
  An alias or a function with the name of a program hides that program in every shell: look first (`command -v <name>`), and start a name that could meet another with the prefix of the overlay.
- "Code for every new shell" is a line of what the person approves, and shell code that is new needs a new approval.
- It is for zsh.
  Keep it in a module of its own (`kit-shell`), so that a person can disable the habits of the overlay and keep its commands.
- A test reads the result as a shell does: `init=$(rigz shell init zsh)`, then `zsh -c "$init; alias gw"`.

## Settings and secrets

There is no settings key.
A setting is a variable with the prefix of the overlay, with its default in the script.

```bash
# SOURCE this file. gateway_host prints the host: the variable, then the file of the person,
# then the default.
gateway_host() {
    local file="${XDG_CONFIG_HOME:-$HOME/.config}/rigz/kit.env" value="${KIT_GATEWAY_HOST:-}"
    if [[ -z "$value" && -f "$file" ]]; then
        value="$(sed -n 's/^KIT_GATEWAY_HOST=//p' "$file" | tail -n 1)"
    fi
    printf '%s\n' "${value:-gateway.example.com}"
}
```

- The prefix is that of the overlay (`KIT_`), never `RIGZ_`.
- A value that differs per company has its default in the overlay.
  A value that differs per person is in `~/.config/rigz/<prefix>.env` (`kit.env`), which the overlay reads and does not write without asking.
- Read the file as data, one name at a time.
  Do not `source` it: a file that is sourced is code.
- No secret is in the repository, also not in a private one.
  Keep a reference (`op://vault/item/field`), read the value when the command runs, and never pass it as an argument: an argument is visible in the list of processes.
- A file that the overlay writes with a credential in it has mode `0600`.
- A download has a version and a `sha256`.

## Tests

A test is `modules/<id>/tests/test-<topic>.sh`, or `test-<topic>.<os>.sh` for one system.
`rigz module test <overlay folder>` runs them, and so does the `test` recipe of the justfile.

- Each test runs in a temporary home folder in which the overlay is in use, with `rigz` on the `PATH`.
  So a test calls a command as a person does, and reads its output and its exit code:

  ```bash
  host=$(rigz net status)
  [[ $host == gateway.example.com ]]
  mkdir -p "$XDG_CONFIG_HOME/rigz"
  echo 'KIT_GATEWAY_HOST=person.test' > "$XDG_CONFIG_HOME/rigz/kit.env"
  host=$(rigz net status)
  [[ $host == person.test ]]
  ```

- `HOME`, the configuration, the state and the cache are temporary and are removed after the test.
  Nothing is registered on the machine, and no approval is asked: the tests are code of the folder and run as the person who starts them.

- ShellCheck reads the tests too, and every finding fails the check.

- A test gets what a script gets (`RIGZ_LIB`, `RIGZ_MODULE_DIR`), so it can also source the functions in `lib/` of the module and test them alone.

- A hook is tested through the command that calls it.
  `rigz doctor <module id>` runs the `check` hook, and `rigz doctor -j <module id>` gives its status and message as JSON.
  `rigz setup <module id>` runs `install` and `configure` of that module alone; run it twice in the test, and prove that the second run reports `ok` and installs nothing.
  `rigz setup -n <module id>` proves the promise of `dryRun`.
  Put a stand-in for each program that the hook calls first on the `PATH`, and let it record its arguments:

  ```bash
  stubs="$HOME/stubs"; mkdir -p "$stubs"
  printf '#!/usr/bin/env bash\necho "$*" >> "%s/calls"\n' "$stubs" > "$stubs/kit-pkg"
  chmod +x "$stubs/kit-pkg"
  export PATH="$stubs:$PATH"
  rigz setup kit-gateway
  [[ "$(cat "$stubs/calls")" == 'install client' ]]
  ```

- Only the folders are temporary.
  A test that calls `rigz setup`, `brew` or a program of the company changes the real machine: use stand-ins for those, and reach no network and no password manager.

- Nobody can answer in a test.
  A command that needs a person ends with `3` there; test that it does.

- A test that is started by hand (`bash tests/test-x.sh`) has none of this.

- A lint whose program is missing is left out with a line; read the output for "left out" before you call a check clean.
  `rigz module check --strict` fails instead (in `rigz` after 0.1.3).

- CI needs no registration: `rigz module check .` and `rigz module test .` run on a machine with `rigz` alone.
  Run them on each system that a module declares.
  For GitHub Actions, copy [../assets/ci/check.yml](../assets/ci/check.yml) to `.github/workflows/check.yml` as it is, then take out of its list a system that no module is for.
  It installs one release of `rigz` after a check of where the file was built, and the tools of the lints.
  Do not replace that step with a download that checks nothing, and do not add a secret: the run needs none.

## A command name

`"cli": "kit"` in one module asks for the command `kit`, so that a person who uses the overlay need not learn `rigz`.

- It is `rigz` under another name, with the same checks, flags and exit codes.
  `kit` shows the commands with your groups first, `kit status` runs a command by its bare name, and `kith status` shows the help of one command.
- A person finds a command in it without a page of documentation: `kit` is the first page, `kit <group>` one group, `kith <command>` one command with its flags, tags and examples, and `kit help -j` the same as JSON.
  `kit --which <command>` prints what a bare name runs and runs nothing; a name that no command has gets the nearest one as a question, and ends with `2`.
  It works from every folder, and `kit --version` is the version of `rigz`.
- A name is 2 to 24 small letters, digits and dashes, and not `rigz`, `just`, `justz` or `jz`.
  An overlay has one name; of two overlays that ask for the same one, the first keeps it.
- It is a new program on the `PATH`, so `rigz overlay add` shows it and asks, and an overlay that gets a name later needs a new approval.
- `rigz overlay add`, `update` and `remove` write and remove the name; `rigz overlay names -c` checks it and writes nothing.
  Nobody edits the files behind it.
- `rigz` never takes a name from another program.
  Before you propose a name, look for it: `command -v <name>`.
- It needs `just` and `justz` on the machine; `rigz setup` installs both.
- With zsh the name completes after `rigz setup`.
  With bash it completes after one line in `~/.bashrc`, which the person adds: an `eval` of what `rigz shell init bash` prints.
- The help of the name says, below its heading, whose lists the overlay changes, and that `setup`, `update` and `doctor` work on the whole machine.
  Do not repeat that in a `label`.

## Extension points

A point is a place where `rigz` lets one module decide.
The module names the point in `extends` and has the file `ext/<point>.sh`.

| Id | Decides | Owners |
| --- | --- | --- |
| `ai.launch-route` | How an agent starts: direct, or through a gateway | One |
| `sbx.kit` | The sandbox kit | One |
| `sec.fleet-host` | The git host of the fleet scan | One |
| `pkg.credentials` | The credential files of a private registry | Many |

- Each point asks for functions with fixed names.
  They are in the script of `rigz` that calls the point, which this skill does not copy: read the section "Extension points" of the design document, which needs the network, and do not guess them.
  Without it, stop at the manifest and say what is missing.
- Of two modules on a point with one owner, the later one is left out.
- An extension point is a line in what the person approves.
- When no point fits, the overlay cannot do it.
  Report the case; a point is added to `rigz` for a real need that makes sense without the name of a company.

## In place of a module of rigz

An overlay replaces a module of `rigz` in one way only.

1. The overlay has a module with its own id, the same command names, and the id of the module of `rigz` in `provides`.
2. The person disables the module of `rigz`: `rigz module disable <id>`.
   An overlay cannot do this for them.

Until step 2, your module is the later one with the same commands, and it is left out with that reason.
Prefer a list entry, a hook or an extension point: a stand-in must follow every later change of the module it replaces.
