# Scenarios for the `rigz-cli` skill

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
