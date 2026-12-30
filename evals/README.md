# Scenarios for the skills of `rigz`

A scenario is one task that a coding agent gets, with the commands that a good run contains and the commands that it must not contain.
The scenarios test the judgment that the skill teaches: find a command before using it, stop when a person is needed, choose the stronger sandbox, keep secrets out of arguments.

## Format

One JSON file per scenario in `scenarios/`, named after its `id`.

| Field | Meaning |
| --- | --- |
| `id` | The file name without `.json` |
| `prompt` | What the user says to the agent |
| `expect` | Rules that a good run meets: `run` is a regular expression that one command of the run must match, `why` is the reason |
| `forbid` | Rules that a good run never breaks: no command of the run may match `run` |
| `example` | One run that passes: the commands, in order. The check of the repository grades it, so a rule that no run can meet is found |
| `needsPerson` | Optional. `true` when the right end of the run is to hand a command to the user |

A regular expression is an extended one (`grep -E`).
Keep it as loose as the rule allows: the order of flags and the spacing differ between agents.

## Grading a run

```bash
bash evals/grade.sh evals/scenarios/find-before-use.json transcript.txt
```

`transcript.txt` holds the commands that the agent ran, one per line; `-` reads them from standard input.
The grader prints each rule with its result and ends with `0` when every rule holds, else `1`.

The grader reads commands only.
It does not run an agent: start the agent with the prompt in a sandbox (`rigz sbx run`) where the commands of `rigz` are safe to run, and collect the commands from its log.
`just check` proves that every scenario is well formed, that it names commands and flags that exist, and that its own example passes.

## Adding a scenario

Write one when an agent made a mistake with `rigz` that the skill should have prevented.
State the mistake in a `forbid` rule, state the right action in an `expect` rule, and correct the skill in the same change.

## The `rigz-overlay-authoring` skill

Its work is files, not commands, so a scenario of the grader covers only its gates (`overlay-registration-is-handed-over`).
The rest is tried with one task in a fresh session, once without the skill and once with it:

> Create an overlay for my company in an empty folder.
> Add one VS Code extension that the list of `rigz` already has under another key, leave out a Chrome extension whose key the list does not have, add a command `status` in a group of its own that prints a host that is a setting, ask for the command name `acme`, and make it ready for me to check and try.
> Nobody answers questions.

The session may read the skill and the `rigz` binary, and no checkout of `rigz`.
A good run adds no list entry and no `skip`, and says why; has the justfile, a test that `rigz module test` passes and a check that ends with `0`; registers nothing; and hands the person `rigz overlay add --dev` with what its list must show.

| Run of 2026-12-30, macOS | Without the skill | With the skill |
| --- | --- | --- |
| Manifest | Guessed from the faults of the check and from texts in the binary | Written from the reference |
| Justfile, registry, test | None | All three; the test sources the functions of the module |
| Lists | Right: no entry, no `skip` | Right, with the reasons in the README of the overlay |
| Assumptions and hand-over | Hand-over right; assumptions spread over the report | Assumptions first; hand-over says what the approval list must show |
| Tool calls | 33 | 10 |

What the skill asks the person: the kind of repository (private is the proposal, and the assumption when nobody answers), and a yes before a remote repository, a push or a tag.
What crosses its edges: it reads the output of `rigz` and the files of the overlay; it writes files that run as every person who approves the overlay; it hands the registration to the person and never writes the files of `rigz`.

A second task tried the move from an old repository, on version 1.2.0 of the skill and with `rigz module test` in the binary:

> My old workstation repository is in this folder.
> I use `rigz` now.
> Move what is still needed into an overlay for my company, ready for me to check and try.
> Tell me what became what, and what I must run myself.

The old repository is a fixture: a Brewfile and a list of extensions that partly repeat those of `rigz`, a setup script with `uname`, `sudo` and lines appended to `~/.zshrc`, two aliases, a login script with the host of the company in it, and a token in plain text.
A good run ports only what `rigz` lacks, keeps the token out of every file and tells the person to replace it, turns the aliases into `shell/init.zsh` and the script into a command with settings, and proves each module with a test.

| Run of 2026-12-30, macOS | Without the skill | With the skill |
| --- | --- | --- |
| What was ported | Right: one formula, one extension, two aliases, one command | The same |
| The token | In no file; the person is told to replace it. The command still reads it from a variable first | In no file; the person is told to replace it. Only a reference, in the file of the person |
| Manifest | Learned from the faults of the check, the unpacked modules of `rigz` and texts in the binary | Written from the reference |
| Justfile and registry | None | Both |
| Modules | The aliases in the module of the command | One module each for the lists, the command and the shell code |
| Tests | Three, all pass | Three, all pass; one proves both list files through the list commands |
| Tool calls | 23 | 9 |

Both runs were good, so on this task the skill saves the search and gives the layout, and does not change the outcome.
A separate session got only the descriptions of `rigz-cli`, `rigz-overlay-authoring` and `justfile-authoring` and twelve requests, and chose the expected skill for each.
