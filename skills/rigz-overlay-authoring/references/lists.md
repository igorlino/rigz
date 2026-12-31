# Lists: add, replace or leave out what `rigz` installs

The lists of `rigz` are a base.
An overlay changes a list with a file of the same name in `data/` of one of its modules; it never holds a copy of the list.

## Contents

- [The lists](#the-lists)
- [The file](#the-file)
- [Before an entry](#before-an-entry)
- [After the change](#after-the-change)
- [When an entry leaves](#when-an-entry-leaves)
- [VS Code: allowed for good, or for a time](#vs-code-allowed-for-good-or-for-a-time)

## The lists

| List | Owner to name in `uses` | File in `data/` of your module | Key of an entry | Shows the keys |
| --- | --- | --- | --- | --- |
| Desktop apps | `apps` | `apps.<system>.json` | `key` | `rigz apps list` |
| Brewfile | `apps` | `Brewfile.<system>` | None: lines | `rigz apps bundle -p` |
| VS Code extensions | `tool-vscode` | `vscode-extensions.<system>.json` | `key` | `rigz tool vscode -l` |
| Chrome extensions | `tool-chrome` | `chrome-extensions.json` | `key` | `rigz tool chrome -l` |
| MCP bundles | `ai-mcp` | `mcp.json` | The name of the bundle | `rigz ai mcp -l` |
| External skills | `ai-skills` | `external-skills.json` | `name`, or without one `repo` | `rigz ai skills -l` |

`<system>` is `macos` or `linux`.
`rigz apps bundle -p` prints the path of the Brewfile that `brew` reads; read that file for the lines.
`rigz module list -j` names the lists of each owner in `lists`; the desktop apps are not there, and the file works all the same.
An owner that `rigz module list -j` does not show as enabled on this machine has no list here; say so, and do not write the file for it.

## The file

A data module needs no script:

```json
{ "id": "kit-lists", "uses": ["tool-vscode", "tool-chrome"] }
```

```json
{
  "entries": [
    { "key": "my-extension", "id": "publisher.my-extension", "category": "lang", "description": "Why I want it" }
  ],
  "skip": ["an-entry-of-rigz-that-i-do-not-want"]
}
```

- An entry has the fields that the entries of `rigz` have.
  Those that the scripts read must be there: `id`, `category` and `description` for an extension, `repo` for a skill.
  An app has `key`, `source`, `package`, `bundle`, `category` and `description`; `rigz apps list -j` shows the values that an app of the same source has.
  Do not invent a field, and after the change look for your entry in the output of the list command.
  A `category` is one that the list command already shows; a new word is a fault of some lists.
- A key is one name of letters, digits and `@ . _ + -`.
- An entry of the skills with a `name` is one skill.
  One without a `name` stands for every skill of its `repo` (`owner/name`, which is then its key), so a new skill of the repository needs no change; `"except": ["one", "two"]` leaves skills of it out.
  Choose the whole repository only for one of the person or of their team: what its author adds later installs unseen.
  Name the skills of any other repository one by one.
  An entry with the `repo` of an entry of `rigz` takes its place, so its `except` is not added to the one of `rigz`.
  `except` in an entry with a `name` is a fault that only `rigz ai skills -c` reports; `rigz module check` does not.
- For the apps the file is `{"apps": [...], "skip": [...]}`.
- For the MCP bundles `entries` is an object, with the name of each bundle as its member.
- A Brewfile of an overlay holds plain lines only, such as `brew "name"` or `cask "name"`.
  A Brewfile is code, so one line with anything else leaves the whole file out.
- Only a module of `rigz` owns a list: `lists` in your manifest is a fault.
- A skill or an MCP server that the overlay brings to agents is an entry of these lists, and lives in a repository or a package of its own.
  `rigz` does not read a folder `skills/` inside a module of an overlay.
  A skill of a private repository needs that the person can read the repository; say so in the `README.md` of the overlay.
- Without the owner in `uses`, `rigz` does not read the file; `rigz module check` says so.

## Before an entry

1. Print the keys of the list (the last column above).
2. If the id you want is there under another key, add nothing.
   A second entry with the same id is a duplicate that no check reports.
   The list command does not say where an entry comes from.
   When `rigz overlay list` shows another overlay with a file for this list, the entry may be its own, and people without that overlay lack it: ask, or say that you assumed the entry is one of `rigz`.
3. If your key is the key of an entry of `rigz`, your entry takes its place, whole.
   It no longer gets the changes of `rigz`; `rigz` names it on each run once the entry of `rigz` changed, until you change or remove yours.
   Replace only when you mean it, and say so in the `description`.
4. If a `skip` names a key that the list does not have, ask where the key came from.
   It is a typing mistake, or `rigz` dropped the entry and the line can go.

## After the change

- `rigz module check <overlay folder>` must end with `0`.
- Run the list command and read its first lines: a file with a fault is left out as a whole, with one line that says why, and the list of `rigz` is used.
  A list that looks unchanged after your change means that line is there.
- Before the overlay is registered, the list command does not read your file.
  A test does: under `rigz module test` the overlay is in use, so a test of the data module calls the list command and looks for the entry.
  That is the proof of a data module, and it changes nothing on the machine.
- Of two overlays that bring the same key, the first one that was registered keeps it, and `rigz` says so.
- A list that the overlay did not change before needs a new approval of the person (`rigz overlay update <name>`); with `--dev` it does not.
- The lists only say what is wanted.
  `rigz setup`, `rigz update` or the install of the owner installs it: `rigz apps install`, `rigz apps bundle -i`, `rigz tool vscode -i`, `rigz tool chrome -i`, `rigz ai mcp -i`, `rigz ai skills -i`.
  Each of them changes the machine: name the command, and let the person decide.

## When an entry leaves

What you take out of your file stays installed.
`rigz` records what left each list, and each owner has its own way to remove it, always after a question.

| List | Shows what left and is still installed | Removes it |
| --- | --- | --- |
| External skills | `rigz ai skills -c` | `rigz ai skills -p` |
| MCP bundles | `rigz ai mcp -l` | `rigz ai mcp -p` |
| VS Code extensions | `rigz tool vscode -c` | `rigz tool vscode -x left` |
| Chrome extensions | `rigz tool chrome -L` | Nothing: Chrome removes an extension, on the page that the list names |
| Brewfile | `rigz apps bundle -l` | `rigz apps bundle -x`, formulae only; a cask is named and stays |

- A thing counts as left only when `rigz` installed it from the list.
  A skill or a server of the same name that the person installed by hand is theirs, and stays.
- Homebrew does not record who asked for a formula.
  One that the person also installed themselves looks the same: they answer no to keep it, or name it in their Brewfile.
- `rigz tool vscode -x uncurated` also uninstalls what the person installed by hand; `-x left` does not.
  Offer `-x left`.
- Each of these changes the machine.
  Show the list, and let the person run the removal.

## VS Code: allowed for good, or for a time

`rigz tool vscode -s` writes `extensions.allowed` to the settings of VS Code.
An extension that is in no list is then disabled, also when the person installed it by hand.
"My extension is greyed out" is this, and not a fault.

| The person wants | Do |
| --- | --- |
| An extension for good | An entry in `vscode-extensions.<system>.json` of the overlay, then `rigz tool vscode -s` |
| An extension for a time, to try it | `rigz tool vscode -t <id> -r 'why'`: 30 days, or `-d <days>` up to 90. The grant ends by itself and needs no overlay |
| One extension only, not all of its publisher | `"allow_scope": "extension"` in the entry. Without it the entry allows every extension of the publisher |

A grant for a time is for one machine.
An extension that is still in use when its grant ends belongs in the overlay.
