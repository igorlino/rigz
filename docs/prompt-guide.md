# Prompt guide

What to say to a coding agent that has the skills of `rigz`.
Copy a prompt, replace what stands in `<angle brackets>` with your own, and send it.

Install the skills first: `rigz ai skills -i` for `rigz-cli`, and `rigz ai skills -i -s rigz-overlay-authoring` for the second one.
You need no special word to start a skill: a plain request is enough.

| Goal | Prompt | Changes |
| --- | --- | --- |
| Use `rigz` on this machine | [See that it works](#see-that-it-works) | nothing |
| | [Find a fault](#find-a-fault) | nothing |
| | [Use a tool without knowing its command](#use-a-tool-without-knowing-its-command) | writes files |
| | [Commit with a clean git](#commit-with-a-clean-git) | writes files |
| | [Run a command with a secret](#run-a-command-with-a-secret) | runs your command |
| Change this machine | [Update the machine](#update-the-machine) | asks first |
| | [Install the apps](#install-the-apps) | changes the machine |
| | [Move from the old tool](#move-from-the-old-tool) | asks first |
| Work with an agent and an overlay | [Run an agent on code you do not trust](#run-an-agent-on-code-you-do-not-trust) | nothing |
| | [An overlay is left out](#an-overlay-is-left-out) | nothing |
| Write an overlay | [Start an overlay](#start-an-overlay) | writes files |
| | [Add to a list](#add-to-a-list) | writes files |
| | [Port an old workstation repository](#port-an-old-workstation-repository) | writes files |
| | [Fix a failing check](#fix-a-failing-check) | writes files |

## Use rigz on this machine

### See that it works

`rigz-cli` · changes nothing

```text
Check this machine with rigz and tell me what is wrong. Change nothing.
```

The agent runs `rigz doctor` and reports each module that is not ok, with the command that repairs it.
It also reads the warnings behind a module that is ok, and names what it could not check.

### Find a fault

`rigz-cli` · changes nothing

```text
git push stopped working on this machine since yesterday, in every repository. Find out with rigz what is wrong.
```

The agent starts with the checks of `rigz` and names the fix that a failed check gives.
It runs no fix that you did not ask for.

> **Say "with rigz" and "this machine".**
> Without them the agent looks only at the repository that it is in, and loads no skill.

### Use a tool without knowing its command

`rigz-cli` · writes files

```text
Lint the Markdown files of this repository with rigz and fix what it can fix on its own.
```

The agent looks the command up in `rigz` before it uses it, then runs it in this repository.

### Commit with a clean git

`rigz-cli` · writes files

```text
Commit the staged changes with the message: <message>. Use the isolated git of rigz.
```

The agent commits with `rigz tool git`, which reads no global configuration and no credential helper.

### Run a command with a secret

`rigz-cli` · runs your command

```text
Check with rigz that the 1Password reference <op://vault/item/field> works, then run <command> with it.
```

The agent checks the reference without printing its value, and passes it to your command through 1Password.
The value is in no argument and in no output.

## Change this machine

### Update the machine

`rigz-cli` · asks first

```text
Update everything on this machine. Show me what would change and wait.
```

The agent names the steps of an update and stops.
After your yes it runs `rigz update`.

### Install the apps

`rigz-cli` · changes the machine

```text
Install the curated desktop apps.
```

The agent installs the apps of the catalog.

> **It stops at a sign-in.**
> An app from the App Store needs you: the agent gives you the command to run in a terminal, and does not try again.

### Move from the old tool

`rigz-cli` · asks first

```text
I used the old tz tool on this machine. Move me to rigz.
```

The agent shows what a migration would do, and gives you the command to run: `rigz migrate` asks you once, and deletes nothing.

## Work with an agent and an overlay

### Run an agent on code you do not trust

`rigz-cli` · changes nothing

```text
I cloned a repository from a stranger. Which rigz launcher do I start Claude Code with, so that it can run the tests?
```

The agent names `sbx-claude`, the launcher of the microVM tier, and says why `s-claude` is not enough here.

### An overlay is left out

`rigz-cli` · changes nothing

```text
rigz says that my overlay is changed since approval. What do I do?
```

The agent looks at the overlays of the machine, explains the message, and gives you the command to run: `rigz overlay update <name>`.
The approval is yours: it does not edit the files of the overlay to make the message go away.

## Write an overlay

### Start an overlay

`rigz-overlay-authoring` · writes files

```text
Set up a rigz overlay in <folder> for my own apps and VS Code extensions.
```

The agent writes the repository of the overlay with one module, and checks it with `rigz module check`.
It gives you the command that registers the overlay; only you can approve what it brings.

### Add to a list

`rigz-overlay-authoring` · writes files

```text
Add <app> to the apps that rigz installs for me, in my overlay at <folder>.
```

The agent adds the entry to the data file of the overlay and checks the module.

### Port an old workstation repository

`rigz-overlay-authoring` · writes files

```text
Move my old workstation repository at <path> into a rigz overlay.
```

The agent sorts what the repository holds into what `rigz` has already, what belongs in the overlay, and what belongs to one machine, and shows you that list before it writes.

### Fix a failing check

`rigz-overlay-authoring` · writes files

```text
rigz module check fails on my overlay at <folder>. Fix what it names.
```

The agent runs the check, repairs each fault that it names in the files of the overlay, and runs it again.

## What the agent does not do

- **It does not approve an overlay.**
  `rigz overlay add` and a new approval need you at a terminal; no flag answers for a person.
- **It does not sign in for you**, and it does not type a password.
  A run that ends with exit code `3` waits for you: the agent hands you the command.
- **It does not use `sudo`.**
  `rigz` asks for the password itself, for the one command that needs it.
- **It does not guess a command.**
  When `rigz` on your machine has no command for the request, the agent says so.

When a result looks wrong, say what you expected and ask the agent to run `rigz doctor -j` and read it.

The prompts were run on Claude Code 2.1.358 on 2026-12-30, with `rigz-cli` 2.2.0.
Four ran to the end: see that it works, find a fault, run an agent on code you do not trust, an overlay is left out.
The others ran until their skill had loaded, in a session with no shell, so the lines under them say what the skill says and not what a run showed.
