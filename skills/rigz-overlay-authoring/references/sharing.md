# Sharing: the kind of repository, a move from an old one, a release

## Contents

- [Which kind of repository](#which-kind-of-repository)
- [Moving an old workstation repository](#moving-an-old-workstation-repository)
- [Before the first push](#before-the-first-push)
- [A release](#a-release)
- [More than one overlay](#more-than-one-overlay)
- [When a part becomes general](#when-a-part-becomes-general)

## Which kind of repository

| Kind | For | Holds | Does not hold |
| --- | --- | --- | --- |
| A public overlay | A community or an open project | Modules that are too special for `rigz` | Anything private |
| A personal overlay, private | One person | Their apps, their shell habits, their own commands | Secrets; a reference to a secret is enough |
| A company overlay, private | The developers of a company | The tools, the hosts and the rules of the company | Secrets, and a copy of code of `rigz` |

The kind is the person's choice, and it decides who reads every file.
Ask once, with the proposal: private, unless they said the overlay is for the public.
When nobody answers, build it as private and say so first in the result.

## Moving an old workstation repository

An old repository of scripts, dotfiles and lists becomes an overlay piece by piece.
Sort every piece first, and show the table before you write a file.
When nobody answers, the table is the first part of the result, and the work goes on.

| The old piece | Becomes |
| --- | --- |
| Something `rigz` already does | Nothing. Look before you port a script: `rigz` prints the groups, and `rigz help -j <group>` the commands of one |
| A list of apps, extensions, formulae or skills | Entries and `skip` in a data module, only where they differ from the list of `rigz` |
| A script with a host, an account or a product of the company in it | A command of a module, with each such value as a setting |
| A step of the old setup or update run | A hook of the module that owns the tool |
| A value of one person | A line in `~/.config/rigz/<prefix>.env`, outside the repository |
| A secret, or a file with one | A reference; the value stays in the password manager |
| A script that is of use to everybody | A proposal for `rigz`, not a module of the overlay |
| A step whose input is gone, or that is for another system | Nothing, named as open in the result. Do not guess what it was for |

- Port, do not copy: a file that still computes paths from its own place, edits a startup file or calls `sudo` fails the check.
- Start with the data module.
  It needs no script, and it shows the person the difference between their old lists and those of `rigz`.
- Most of an old repository usually becomes nothing, because `rigz` does it.
  A small overlay is the right result; do not port a script to keep it.
- A secret in plain text in the old repository is spent: it is in a file, and often in the history.
  Tell the person to replace it at its source and to store the new one in the password manager.
  Name the file and the line, never the value, also not in the result.
- Old lines in `~/.zshrc` (aliases, exports, a path of the old repository) stay there, and an old alias wins over or doubles one of `shell/init.zsh`.
  List them for the person to remove; the overlay does not edit the file.
- Keep the old repository until the person has run a setup and an update with the overlay.
  Deleting or archiving it is their step.
- The machine itself moves with `rigz migrate`, which the `rigz-cli` skill covers.

## Before the first push

- No secret, in any file and in any commit.
- For a public overlay: no private host, account or name of a person, also not in a test, an example or the history.
  Use `example.com` and invented names.
- State in `README.md`: what the overlay brings, the systems of each module, the version of `rigz` it was tested with, and for a public one the license.
- `just check` ends with `0`.
- On GitHub, the workflow of [../assets/ci/check.yml](../assets/ci/check.yml) is in `.github/workflows/`, so that every push and pull request runs the same check.
  A run on macOS costs more minutes of a private repository: keep it only when a module is for macOS.
- Protect the main branch of a company overlay and review every change: its code runs with the rights of every developer who approved it.

## A release

People register a tag, never a branch tip and never `--dev`:

```bash
rigz overlay add git@example.com:team/rigz-overlay.git --ref v1.4.0
rigz overlay update rigz-overlay
```

- `rigz` pins a git address to one commit; only `rigz overlay update` moves the pin.
- The update asks again only when the new content brings more: a hook, shell code, an extension point, a command name, a command that needs root, a download, or a list that the overlay did not change before.
  Say in the notes of the release which of these changed, so that the question is no surprise.
- An overlay that differs from what was approved is left out with "changed since approval".
  The fix is `rigz overlay update <name>` by the person, never an edit of the copy that `rigz` keeps.
- A new machine gets `rigz`, the overlay and its command name with one line: `rigz bootstrap -o <folder or git address>`.
- A dev container names the overlay in the option `overlay` of the Feature of `rigz`.
  The build adds no overlay, because the approval is the person's: the container says the command to run at each attach, until the overlay is there.
  Do not work around that in a `postCreateCommand`; without a terminal `rigz overlay add` ends with `3`.
- Test the overlay again when `rigz` has a new release, and read its changelog for new command names: a command of `rigz` with the name of one of yours in the same group leaves your module out.

## More than one overlay

A module is as private as the repository that holds it.

- A module that only some people want stays in the shared overlay, and the others disable it.
  Make a second overlay when people must not read the module, not when they only do not need it.
- `rigz` loads its own modules first, then the overlays in the order of registration.
  Of two modules that want the same id, command, command name, list key or single-owner point, the later one loses, and `rigz` says so.
- An overlay does not contain another overlay and does not register one.
  Each person adds each overlay, and approves each one.
- A module can name a module of another overlay in `requires`; it is then disabled, with the reason, on a machine without that overlay.

## When a part becomes general

A module that others could use moves to `rigz`, as a proposal there.

1. Take every private value out: each one becomes a setting or an extension point.
2. Port the module; do not copy a file that still names the company.
3. Leave the private part in the overlay, as the owner of the point or as data.

The other direction is as normal: a command that is of use to one company only moves out of `rigz` into the overlay of that company.
