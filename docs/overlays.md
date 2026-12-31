# Overlays: a repository that builds on `rigz`

`rigz` holds what every developer machine can use.
What one person, one team or one company needs is in an overlay: a repository of its own, with modules that `rigz` loads beside its own.
This page says how to lay such a repository out, and what belongs in it.
The contract of a module, of a hook and of an extension point is in [design.md](design.md).

## What an overlay gets

A repository of scripts for a team has to become a tool before others use it: a command, help, an installer, a way to update, checks.
An overlay skips that work.
You write a manifest, and a script or a list; `rigz` and [`justz`](https://github.com/igorlino/justz) give the rest.

For the person who uses it:

| They get | From |
| --- | --- |
| One command with your name, which runs your commands by their bare name (`kit status`) | `cli` in the manifest; "A command name of its own" below |
| A first page of help with your groups first, and a page for each command with its flags and examples | The manifest, as `justz` presents it |
| Completion of groups, commands and flags in zsh and bash | Written by `rigz`, from the manifest |
| A new machine with your overlay in one command, once `rigz` is there, and a dev container | `rigz bootstrap -o <folder or git address>`, and the option `overlay` of the Feature |
| One action that checks and repairs everything, yours included | Your hooks run in `setup`, `doctor` and `update` |
| The same meaning of `-h`, `-n`, `-j`, `-y`, `-q`, `-v` and `-c` in every command | `rigz module check` holds your commands to the reserved flags |

A person finds a command without reading a page of documentation, because every way in reads the one manifest:

| They type | They get |
| --- | --- |
| `kit` | The first page: the commands of the binary, your groups, then the groups of `rigz` |
| `kit net` | One group, with each command and its flags |
| `kith status` | One command: what it does, its flags and its examples; it runs nothing |
| `kit status`, `kit git` | The command by its bare name, yours or one of `rigz`; `kit --which git` says what the name runs (`tool git`) |
| A wrong name | The nearest command as a question, and exit code `2` |
| `kit <Tab>` | The groups, the commands and the flags |
| `kit help -j` | The same data as JSON, for a tool or an agent |

The name works from every folder.
`rigz` writes the files behind the name again when a manifest changed: when it runs a command of a module, the help or `rigz module`, and before the page of a bare name (`kit`) or of a bare group (`kit net`).
`kith` runs no `rigz`, so it shows the files as the last of these left them.
So the help and the completion know a new command after an upgrade of `rigz` or of the overlay, and nobody keeps a second copy of the help in step by hand.

For you, who writes it:

| You get | From |
| --- | --- |
| No command-line program to write: no argument table, no help text, no completion, no installer | The manifest is the only declaration |
| A change of a list of `rigz` (apps, editor extensions, MCP servers, skills) without a copy of it | "Data lists" below |
| A variant of something `rigz` does, without a fork | The extension points, in "What an overlay can change" below |
| Lints of the manifest and of each script, and tests that run in a temporary home folder | `rigz module check` and `rigz module test` |
| A CI workflow for macOS and Ubuntu that needs no secret | [`templates/overlay/ci/check.yml`](../templates/overlay/ci/check.yml) |
| The same help in the folder of the overlay and below it, before the overlay is in use: `jz` runs, `jzh claude` explains, for your recipes and every command of `rigz` | The justfile and the registry of [`templates/overlay`](../templates/overlay), and the two short names of `justz` |
| An agent that knows the rules of an overlay | The skill `rigz-overlay-authoring` |

For the team that trusts it:

| It gets | From |
| --- | --- |
| A yes of each person, at a terminal, to what the overlay brings | `rigz overlay add` |
| A pin to one commit, and a new question only when the overlay brings more | `rigz overlay update` |
| An overlay that is left out when its files change after the approval | The check of the approval, before a module loads |
| Private names that stay private | The overlay holds them; `rigz` is public and holds none |

The name does not remove the commands of `rigz`: `kit setup` is `rigz setup`, and the first page lists the groups of `rigz` below yours.
What it removes is the need to know which command is yours and which is of `rigz`.

It costs two programs on the machine, `just` and `justz`, which the bootstrap and `rigz setup` install.
Without a command name an overlay needs neither.

`docs/assets/overlay.txt` holds what the name of a small overlay prints, and a test keeps it true.

## Which kind of repository

| Kind | For | Holds | Does not hold |
| --- | --- | --- | --- |
| `rigz` itself | Everybody | Tools and apps that are of use without an account at one company | A name of a company, a private host, an account or a person |
| A public overlay | A community or an open project | Modules that are too special for `rigz` | Anything private |
| A personal overlay, private | One person | Their apps, their shell habits, their own commands | Secrets; a reference to a secret is enough |
| A company overlay, private | The developers of a company | The tools, the hosts and the rules of the company | Secrets, and a copy of code of `rigz` |

Three questions place a change.

1. Is it of use to somebody without your accounts and hosts?
   Then it belongs in `rigz`.
2. Does it name a host, an account, a team or a product of one company?
   Then it belongs in the overlay of that company, whole.
3. Is it a variant of something `rigz` does (another launch route, another registry)?
   Then `rigz` gets or has an extension point, and the overlay owns it.

Never keep a fork of `rigz` for a company.
A fork must be merged with every release; an overlay is loaded by it.

## Layout

An overlay looks like `rigz`: `modules/<id>/module.json`, and beside it the scripts.

```text
my-overlay/
  README.md
  justfile              check, lint, test
  .gitignore
  modules/
    kit-gateway/        a group of commands, hooks, an extension point
      module.json
      status.sh
      hooks/check.sh
      ext/ai.launch-route.sh
      lib/
      tests/test-gateway.sh
    kit-apps/           data only: more apps for the catalog
      module.json
      data/apps.macos.json
```

- Start every module id with one prefix (`kit-`), so that no id meets one of `rigz` or of another overlay.
- One module is one tool or one concern, so that a person can disable it alone: `rigz module disable kit-gateway`.
- Give the commands of a company a group of their own (`rigz net status`).
  Do not add commands to a group of `rigz`.
- A module never reads a file of another module by its path.
  It names the module in `requires` or `uses` and asks `module_dir`.

## What an overlay can change

| Need | How |
| --- | --- |
| A new command | A module with a group and `<command>.sh` |
| A step in `rigz setup`, `rigz doctor` or `rigz update` | A hook in `hooks/` of a module |
| More apps, or fewer, or other fields of one | `data/apps.<system>.json` in a module that names `apps` in `uses`: `{"apps": [...], "skip": [...]}`, entries match by `key` |
| Other VS Code extensions, Chrome extensions, MCP bundles or external skills | A file of the same name as the list, in `data/` of a module that names the owner in `uses`; see "Data lists" below |
| More lines in the Brewfile | `data/Brewfile.<system>` in a module that names `apps` in `uses`; plain lines only |
| Another way to start an agent, another sandbox kit, the git host of the fleet scan, the credential files of a private registry | The file `ext/<point>.sh` of a module that names the point in `extends` |
| Another version of a whole module of `rigz` | A module with the id of that module in `provides`; the person disables the one of `rigz` |

An overlay cannot change a script of `rigz`, and it cannot add an extension point.
When no point fits, ask for one in `rigz` with the case that needs it.
A point is added for a real need, and it must make sense without the name of your company.

## Data lists

The lists of `rigz` are a base.
The apps and the extensions of one person are never those of another, so an overlay changes a list without a copy of it.

| List | Owner to name in `uses` | File in `data/` of your module | Key of an entry |
| --- | --- | --- | --- |
| VS Code extensions | `tool-vscode` | `vscode-extensions.<system>.json` | `key` |
| Chrome extensions | `tool-chrome` | `chrome-extensions.json` | `key` |
| MCP bundles | `ai-mcp` | `mcp.json` | The name of the bundle |
| External skills | `ai-skills` | `external-skills.json` | `name`, or without one `repo` |
| Brewfile | `apps` | `Brewfile.<system>` | None: lines |

```json
{
  "entries": [
    { "key": "my-extension", "id": "publisher.my-extension", "category": "lang", "description": "Why I want it" }
  ],
  "skip": ["an-entry-of-rigz-that-i-do-not-want"]
}
```

- An entry with the key of an entry of the list takes its place, whole; any other entry is added.
  An entry has the fields that the list of `rigz` has, and those that its scripts read must be there: `id`, `category` and `description` for an extension, `repo` for a skill.
- A key is one name of letters, digits and `@ . _ + -`: no `/`, no `..`, no space.
  The repository of an entry for a whole repository is the one key with `/` in it; see "External skills: one skill, or a whole repository".
  A text of an extension or a skill does not start with `-`, and no text has a tab or a line end.
- `skip` names keys of the list.
  A key that the list does not have is named in a line and changes nothing else: a later version of `rigz` can drop an entry that you left out.
- For the MCP bundles `entries` is an object, with the name of each bundle as its member.
- A Brewfile of an overlay holds plain lines only, such as `brew "name"` or `cask "name"`.
  A Brewfile is code, so a line with anything else leaves the whole file out.
- A file with a fault is left out as a whole, with a line that says why, and the list of `rigz` is used.
- Of two overlays that bring the same key, the first keeps it, and `rigz` says so.
- An entry of yours that took the place of one of `rigz` does not get the later changes of that one.
  `rigz` names the entry when the one of `rigz` changed since, until you change or remove yours.
- What you take out of your file stays installed until you say otherwise.
  `rigz` records what left each list: an entry that you or `rigz` took out, or the entries of an overlay that was removed.
  For skills the check names what left and is still installed, and `rigz ai skills -p` removes it after a question (`-y` asks nothing; without a terminal and without `-y` nothing is removed).
  A skill counts only when its installed copy came from the repository that the list named, as the `skills` CLI recorded it; a skill of the same name that you installed from elsewhere with `npx skills add` is yours, and stays.
  For the MCP bundles `rigz ai mcp -l` and `-c` name what left, and `rigz ai mcp -p` uninstalls it after the same question.
  A server counts only when it runs the package of the bundle; one that you registered under the same name with `npx add-mcp` is yours, and stays.
  For VS Code an extension that left is uncurated, so the check fails on it; it says which of the uncurated left the list, and `rigz tool vscode -x left` uninstalls only those, after the same question.
  `-x uncurated` also uninstalls what you installed by hand; `-x left` does not.
  For Chrome `rigz` removes nothing: it does not install an extension either, the Web Store does, and a profile is Chrome's own.
  The check names what left and is still installed, and `rigz tool chrome -L` lists each with its profile and the page of Chrome that removes it.
  For the Brewfile `rigz apps bundle -l` lists what left and is still installed, and `rigz apps bundle -x` uninstalls the formulae after the same question.
  Homebrew does not record who asked for a formula, so one that you also installed yourself looks the same: answer no to keep it, or name it in your Brewfile.
  What Homebrew does record is used: a formula that came as a dependency, or that another installed formula needs, stays.
  A cask is an app, and is named and not uninstalled.
  A file of yours with a fault makes nothing leave.
- When `rigz` renames a key, your file is told: a `skip` of the old key names the new one, and an entry of yours under the old key is added beside the entry of `rigz`, with a line that says so.
- `rigz setup`, `rigz doctor` and `rigz update` read the changed lists, as each command does.
  `rigz apps bundle -p` prints the Brewfile that `brew` reads, with your lines in it.
- Only a module of `rigz` owns a list: `lists` in the manifest of your module is a fault.
- `rigz module check` reads these files, and `rigz overlay add` names each list that an overlay changes.
  A list that an overlay did not change before needs a new approval.

### External skills: one skill, or a whole repository

An entry with a `name` is one skill of its repository.
An entry without a `name` stands for every skill of its repository, so a skill that is new there installs with the next `rigz setup` or `rigz update`, and your file does not change.

| You want | Entry |
| --- | --- |
| Every skill of a repository | `{ "repo": "owner/skills" }` |
| Every skill but some | `{ "repo": "owner/skills", "except": ["one", "two"] }` |
| Some skills only | `{ "name": "one", "repo": "owner/skills" }`, one entry for each |
| Every skill, and one only when a person asks for it by name | `{ "repo": "owner/skills" }` and `{ "name": "one", "repo": "owner/skills", "optional": true }` |

```json
{
  "entries": [
    { "repo": "my-team/agent-skills", "except": ["not-for-me"] },
    { "name": "one-skill", "repo": "someone/many-skills" }
  ],
  "skip": ["a-skill-of-rigz", "owner/a-whole-repository-of-rigz"]
}
```

- The key of an entry for a whole repository is its `repo`, written as `owner/name`.
  An entry of yours with the `repo` of such an entry of `rigz` takes its place, whole: its `except` is yours, and does not add to the one of `rigz`.
  `skip` takes a repository as it takes a name.
- An entry with a `name` decides about its skill, also when an entry for its repository is there.
  `except` in an entry with a `name`, or `optional` in one without, is a fault that `rigz ai skills -c` names.
- To take one skill out of a repository that `rigz` installs whole, repeat the entry of the repository with your `except`.
  To keep only some, put the repository in `skip` and add an entry for each skill.
- `rigz ai skills -i` asks the repository what it has, with `npx skills add <repo> --list`, and records the answer.
  A skill that its author hides from that list installs only through an entry with its name.
  When the repository does not answer, the skills that are installed from it are still updated, and a new one waits for the next run.
- A whole repository is trust in its author: what they add later installs without a look from you.
  Use it for a repository of your own or of your team, and name the skills of any other.
- A skill of a whole repository has left when the repository no longer has it, when `except` names it, or when the entry is gone; `rigz ai skills -p` removes it after the question.
  That counts for every skill that is installed from the repository, also for one that you installed from it by hand: give it an entry with its name to keep it.
- Of two whole repositories with a skill of the same name the first in the list installs it, and `rigz ai skills -l` names both.

### VS Code extensions: allowed for good, or for a time

`rigz tool vscode -s` writes `extensions.allowed` to the settings of VS Code, so an extension that is in no list is disabled, also when you installed it by hand.

| You want | Do |
| --- | --- |
| An extension for good | An entry in `vscode-extensions.<system>.json` of your overlay, then `rigz tool vscode -s`. It is then a curated extension like one of `rigz` |
| An extension for a time, to try it | `rigz tool vscode -t <id> -r 'why'`: 30 days, or `-d <days>` up to 90. The grant ends by itself |
| One extension only, not all of its publisher | `"allow_scope": "extension"` in the entry. Without it the entry allows every extension of the publisher |

A grant for a time is for one machine and is in `~/.config/rigz/vscode-extra.json`.
An extension that you still use when its grant ends belongs in the overlay.

## Values, settings and secrets

- A value that differs per company (a host, a group path, an account id) is a setting of the overlay, with a default in the overlay.
  It is never a value in `rigz`.
- A value that differs per person is in a file of that person, `~/.config/rigz/<overlay>.env`, which the overlay reads and never writes without asking.
- A setting of an overlay starts with a prefix of its own (`KIT_`), not with `RIGZ_`.
- No secret is in the repository, also not in a private one.
  Keep a reference (`op://vault/item/field`) and let the command read the value when it runs.
- A file that the overlay writes with a credential in it has mode `0600`, and the value never is an argument of a command.
- Pin every download with a version and a `sha256`, as `rigz` does.

## Working on an overlay

A coding agent that writes the overlay with you has a skill for it: `rigz ai skills -i -s rigz-overlay-authoring`.

```sh
rigz overlay add --dev ~/work/my-overlay   # the folder itself; for its author only
rigz module check modules/kit-gateway      # the manifest, the scripts and the lints
rigz module test .                         # the tests of every module
rigz doctor kit-gateway                    # its check hook
```

- Give the repository a `just check` that runs `rigz module check` on every module and then every test: copy the two files of [`templates/overlay`](../templates/overlay), the justfile and `config/commands.json`, and write the name of your overlay in `name` of the second.
  They are for you and for your CI; they are never on the `PATH` of a person who uses the overlay.
  A bare `just` in the folder shows one page, as `justz` presents it: your recipes, then `rigz` with its own commands (`just help rigz`), then the groups of `rigz`.
  The registry imports that of `rigz` for it, which needs `justz` 0.14.0 or newer; an older `justz` shows only your recipes.
  The justfile imports the recipes of `rigz` from its state folder, so `just ai claude` in the folder is `rigz ai claude`; on a machine without `rigz` only your recipes exist.
  A recipe of yours wins over a command of `rigz` with the same name.
  The completion of `justz` and `justz check` follow the import: the check compares your recipes with your registry, and reports nothing about a command of `rigz`.
- For the CI of the overlay, copy [`templates/overlay/ci/check.yml`](../templates/overlay/ci/check.yml) to `.github/workflows/check.yml`.
  It gets one release of `rigz`, used only when GitHub confirms that the workflow of `rigz` built the file, and runs `rigz module check .` and `rigz module test .` on Ubuntu and macOS.
  It needs no secret, no registration and neither `just` nor `justz`, and it installs what the lints need: without ShellCheck `rigz` leaves that lint out, and a run would pass with less than it claims.
  Keep in its list the systems that a module declares, and raise `RIGZ_VERSION` when you test the overlay with a newer `rigz`.
- A test is `modules/<id>/tests/test-<topic>.sh`, and `rigz module test <folder>` runs it in a temporary home folder in which the overlay is in use, with `rigz` on the `PATH`.
  So a test calls a command of the overlay as a person does (`rigz net status`), and needs no registration, on your machine and in CI.
  The tests are code of the folder and run as you; only the home folder, the configuration and the state are temporary.
  A test uses stand-ins for the programs of the company, and reaches no network and no password manager.
- `rigz module check` leaves out a lint whose program is missing (`jq`, `shellcheck`, `zsh`, bash 5) and says so; with `--strict` that is a fault.
  Use `--strict` in CI once the release of `rigz` there has it (after 0.1.3).
- `rigz module check` holds a script to four rules of `rigz`: no `uname`, no `sudo`, no write to a startup file, no download that runs in a shell.
  It reads one line at a time and names the line; one justified case gets `# idiom-ok: <rule>` at the end of its line, with the reason.
- A reserved flag (`-h`, `-n`, `-j`, `-y`, `-q`, `-v`, `-c`) keeps its meaning in every command of an overlay; `rigz module check` fails otherwise.
- State the version of `rigz` that the overlay was tested with in its `README.md`, and test again when `rigz` has a new release.

## Giving an overlay to others

```sh
rigz overlay add git@example.com:team/rigz-overlay.git --ref v1.4.0
rigz overlay list
rigz overlay update rigz-overlay
```

- `rigz` shows what the overlay brings and asks the person at a terminal.
  No flag answers for them: the approval is what keeps a changed overlay from running.
- A git address is pinned to one commit.
  Tag the releases of the overlay, and tell people the tag.
- `rigz overlay update` asks again only when the new content brings more: a hook, shell code, an extension point, a stand-in, a root right or a download.
  Say in the notes of a release which of these changed, so that the question is no surprise.
- Protect the main branch of a company overlay and review every change.
  Its code runs with the rights of every developer who approved it.

## More than one overlay

A module is as private as the repository that holds it.
An overlay has no private part: whoever can read the repository gets every module of it.

So a module for fewer people goes in a second overlay, and a machine registers both.

| Overlay | Who can read it | Example of a module |
| --- | --- | --- |
| A public overlay | Everybody | A tool for one open project |
| The company overlay | Every developer of the company | The gateway, the private registry |
| A team overlay | One team | The commands of one product |
| A personal overlay | One person | Their apps and aliases |

- `rigz` loads its own modules first, then the overlays in the order of registration.
  Of two modules that want the same id, command or single-owner point, the later one is left out with the reason.
- An overlay does not contain another overlay, and it does not register one.
  Each person adds each overlay, and approves each one.
- A module of one overlay can name a module of another in `requires`; it is then disabled, with the reason, on a machine that lacks the other overlay.
- A module that only some people want stays in the shared overlay, and the others disable it: `rigz module disable <id>`.
  Use a second overlay when people must not read the module, not when they only do not need it.

## A command name of its own

An overlay can ask for one command name, such as `kit`, so that a person who uses your overlay need not learn `rigz`.
Name it in `cli` of one module:

```json
{
  "id": "kit-net",
  "cli": "kit",
  "groups": {
    "net": {
      "label": "Network of the team",
      "commands": { "status": { "desc": "Show the state of the gateway" } }
    }
  }
}
```

- The name is `rigz` under another name, with the interface of `justz`: `kit` shows the commands with your groups first, `kit help net` a group with its examples, `kith status` the help of one command, and `kit status` runs a command by its bare name.
- Every command works through it, those of `rigz` too: `kit setup` and `rigz setup` are one action.
  A command gets the same checks, flags and exit codes, because every recipe starts `rigz`.
- `rigz overlay add` shows the name, and asks: it is a new program on the `PATH`.
  An overlay that gets a name later needs a new approval.
- `rigz overlay add`, `update` and `remove` write and remove the name, `rigz setup` writes it again, and `rigz doctor` checks it.
  `rigz overlay names` does only that; `-c` checks and writes nothing.
- The line below the heading of its help says what the name is: `rigz` with your overlay, the modules whose lists the overlay changes, and that `setup`, `update` and `doctor` work on the whole machine.
- With zsh the name completes its groups, commands and flags: `rigz` keeps the completion of `justz` in its state folder, and its startup block loads it where `compinit` ran before the block.
  With bash it does the same after one line in `~/.bashrc`, which is yours to add: `eval "$(rigz shell init bash)"`.
- `rigz help -j` lists the names under `names`, each with its overlay, so that an agent knows that `kit` and `rigz` are one program.
- A new machine that has `rigz` gets its prerequisites, your overlay and its name with one command and one approval: `rigz bootstrap -o <folder or git address>`.
  A dev container names the overlay in the option `overlay` of the Feature of `rigz`.
  The build adds no overlay, because it has nobody to ask; the container says the command to run each time you attach, until the overlay is there.
- It needs `just` and `justz` on the machine; the bootstrap and `rigz setup` install both.
  The name is a shim of `justz` on files that `rigz` writes in its state folder; nobody edits them, and the justfile of your checkout is never on the `PATH`.
- `rigz` never takes a name from another program: a file that `justz` did not write, or a shim of another project, stays as it is, and `rigz` says so.
- `tz`, the old name of `rigz` on a migrated machine, is such a name without an overlay: `rigz overlay names` writes and checks it too.
  An overlay that asks for `tz` in `cli` has it in its place.
  Of two overlays that ask for one name, the first keeps it.
- A name is 2 to 24 small letters, digits and dashes, and not `rigz`, `just`, `justz` or `jz`.
  An overlay has one name.
- Give each group a `label`: the first page of the help prints it.
- Give a command a name that no command of `rigz` has.
  With the name of a command in a group of `rigz` (`git`), the bare name is ambiguous for everybody: `kit git` ends with `2` and lists both, for your command and for that of `rigz`.
  With the name of a command of the binary (`doctor`), the bare name runs that of `rigz`, and yours needs its group (`kit net doctor`).
  No check finds this.
  `kit --which <command>` shows it: it lists both commands for an ambiguous name, and says that the name is a recipe for a command of the binary.

## A public overlay

- Check before the first push that no file names a private host, an account or a person, also not in a test and not in the history.
- State the license, and the systems that each module supports.
- Do not ask for a secret in a public issue; `rigz module list -j` gives what a report needs.

## When a part of an overlay becomes general

A module of an overlay that others could use moves to `rigz`.

1. Take every private value out: each one becomes a setting or an extension point.
2. Port the module; do not copy a file that still names the company.
3. Leave the private part in the overlay as the owner of the point, or as data.

The other direction is as normal: a command that turns out to be of use to one company only moves out of `rigz` into the overlay of that company.
