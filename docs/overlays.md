# Overlays: a repository that builds on `rigz`

`rigz` holds what every developer machine can use.
What one person, one team or one company needs is in an overlay: a repository of its own, with modules that `rigz` loads beside its own.
This page says how to lay such a repository out, and what belongs in it.
The contract of a module, of a hook and of an extension point is in [design.md](design.md).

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
    acme-gateway/       a group of commands, hooks, an extension point
      module.json
      status.sh
      hooks/check.sh
      ext/ai.launch-route.sh
      lib/
      tests/test-gateway.sh
    acme-apps/          data only: more apps for the catalog
      module.json
      data/apps.macos.json
```

- Start every module id with one prefix (`acme-`), so that no id meets one of `rigz` or of another overlay.
- One module is one tool or one concern, so that a person can disable it alone: `rigz module disable acme-gateway`.
- Give the commands of a company a group of their own (`rigz acme status`).
  Do not add commands to a group of `rigz`.
- A module never reads a file of another module by its path.
  It names the module in `requires` or `uses` and asks `module_dir`.

## What an overlay can change

| Need | How |
| --- | --- |
| A new command | A module with a group and `<command>.sh` |
| A step in `rigz setup`, `rigz doctor` or `rigz update` | A hook in `hooks/` of a module |
| More apps, or fewer, or other fields of one | `data/apps.<system>.json` in a module that names `apps` in `uses`; entries match by id |
| Other VS Code extensions, Chrome extensions, Brewfile lines, MCP bundles or external skills | Not yet: these lists are not open to an overlay. Until they are, a person allows one VS Code extension for a time with `rigz tool vscode -t`, and an overlay installs what it needs in a hook of its own |
| Another way to start an agent, another sandbox kit, the git host of the fleet scan, the credential files of a private registry | The file `ext/<point>.sh` of a module that names the point in `extends` |
| Another version of a whole module of `rigz` | A module with the id of that module in `provides`; the person disables the one of `rigz` |

An overlay cannot change a script of `rigz`, and it cannot add an extension point.
When no point fits, ask for one in `rigz` with the case that needs it.
A point is added for a real need, and it must make sense without the name of your company.

## Values, settings and secrets

- A value that differs per company (a host, a group path, an account id) is a setting of the overlay, with a default in the overlay.
  It is never a value in `rigz`.
- A value that differs per person is in a file of that person, `~/.config/rigz/<overlay>.env`, which the overlay reads and never writes without asking.
- A setting of an overlay starts with a prefix of its own (`ACME_`), not with `RIGZ_`.
- No secret is in the repository, also not in a private one.
  Keep a reference (`op://vault/item/field`) and let the command read the value when it runs.
- A file that the overlay writes with a credential in it has mode `0600`, and the value never is an argument of a command.
- Pin every download with a version and a `sha256`, as `rigz` does.

## Working on an overlay

```sh
rigz overlay add --dev ~/work/my-overlay   # the folder itself; for its author only
rigz module check modules/acme-gateway     # the manifest, the scripts and the lints
rigz doctor acme-gateway                   # its check hook
```

- Give the repository a `just check` that runs `rigz module check` on every module and then every test.
  Run it in the CI of the overlay, on each system that a module declares.
- A test uses a temporary home folder and stand-ins for the programs of the company.
  It reaches no network and no password manager.
- A reserved flag (`-h`, `-n`, `-j`, `-y`, `-q`, `-v`, `-c`) keeps its meaning in every command of an overlay; `rigz module check` fails otherwise.
- State the version of `rigz` that the overlay was tested with in its `README.md`, and test again when `rigz` has a new release.

## Giving an overlay to others

```sh
rigz overlay add git@example.com:acme/rigz-overlay.git --ref v1.4.0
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
