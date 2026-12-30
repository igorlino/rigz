# Migration from the old tool

`rigz` grew from an older tool, `tz`.
`rigz migrate` moves a machine from `tz` to `rigz`: it copies and keeps, and deletes nothing.

```sh
rigz migrate -n    # the items, and what the migration would do with each; changes nothing
rigz migrate       # asks once, then does it
```

## What it does

| Item | What happens |
| --- | --- |
| The configuration and the state of the old tool | Copied to the folders of `rigz`; a file that the new place has already is left, and nothing is written over |
| The lines of the old tool in `~/.zshrc` | Taken out, and the block of `rigz` written |
| The old shims | Replaced by the shims of `rigz` |
| A file that is replaced | First copied to the state folder of `rigz` |
| The old folders | They stay |

A second run changes nothing.

| Flag | Meaning |
| --- | --- |
| `-n`, `--dry-run` | Print what would be done, and change nothing |
| `-y`, `--yes` | Do not ask before the changes |
| `-j`, `--json` | Print the items as JSON, with `-n` or after the run |

## The old name

After the migration `tz` and `tzh` run `rigz`.
Where `justz` is installed they are shims of `justz` on files that `rigz` writes, so a bare command name works as before: `tz git` is `rigz tool git`.
Where it is not, they are plain scripts that run `rigz`.

In a script, and as an agent, write `rigz` and the full path of the command.

## Old settings

A variable that the old tool read as `TZ_<NAME>` is still read, with a warning that names the new `RIGZ_<NAME>`.
A startup file that still exports one keeps its effect until you rename it.

A line that a tool command of the old tool wrote to the startup file, with the mark "(managed by toolz)", keeps its text.
The tool commands of `rigz` find and remove their own lines by that mark.

## Skills

The `rigz-cli` skill takes the place of the `tz-cli` skill of the old tool, and documents the name `tz`.
