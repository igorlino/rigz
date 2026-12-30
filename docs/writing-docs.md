# Writing documentation

How the documentation of this repository is organized, for people and agents who change it.
The goal: a reader finds a fact in one obvious place, and a new feature does not make an existing page harder to read.

## Two kinds of page

| Kind | Pages | Says |
| --- | --- | --- |
| For a person who uses `rigz` | The README and every page of `docs/` except `design.md` | What `rigz` does today |
| For a person who changes `rigz` | [design.md](design.md), `AGENTS.md`, `CONTRIBUTING.md` | Why it is built this way, the contract of a module, and what is planned |

A page for users names only what the binary does now.
A command or a flag that is planned and not built is in "State of the implementation" of the design, and in no other place.

## One home per fact

Every fact has one page that owns it.
Other pages link to that page; they do not restate it.

| When you add or change... | Update | Do not |
| --- | --- | --- |
| A command or a flag of a module | The manifest of the module (`module.json`), then the reference of its group in `skills/rigz-cli/references/` when judgment changes | List the flags of a module in `docs/` |
| A command or a flag of the binary (`setup`, `doctor`, `overlay`, ...) | Its `--help` text, then [commands.md](commands.md) | Describe the flag in the README |
| An exit code, a reserved flag or a JSON field | `internal/exit` or the code, then [commands.md](commands.md) and `skills/rigz-cli/SKILL.md` | |
| An install method or a requirement | [installation.md](installation.md) | |
| A folder that `rigz` writes, a setting or an environment variable | [configuration.md](configuration.md) | |
| A boundary, a rule for root, downloads, overlays or secrets | [security.md](security.md) | Restate it in `SECURITY.md` |
| How an update of a dependency is judged | "Upstream updates" in [security.md](security.md) | |
| What an overlay gets from `rigz` and `justz` | "What an overlay gets" in [overlays.md](overlays.md); the README and the website carry a short form | Add a benefit to the README that the table does not have |
| The terminal under "Your own tool on top" | `docs/assets/overlay.txt`, written by `just banner` from `tests/fixtures/overlay-demo` | Edit the block of the README by hand |
| What an overlay can change, and how to write one | [overlays.md](overlays.md), then the `rigz-overlay-authoring` skill | |
| What an agent needs to know | [for-agents.md](for-agents.md) for the contract, `skills/rigz-cli/` for the judgment | |
| A request that a person gives an agent | [prompt-guide.md](prompt-guide.md): one unit for each goal, with the skill and what the prompt changes above the block | Repeat the rules of a skill on that page |
| What the migration does | [migrate.md](migrate.md) | |
| The comparison with another tool | [why.md](why.md) | |
| A symptom and its fix | [faq.md](faq.md) | |
| The contract of a module, a hook or an extension point | [design.md](design.md) | |
| Something that is planned, or differs from the design | "State of the implementation" in [design.md](design.md) | Name it on a page for users |
| The pitch, the quickstart or the list of pages | The README, then the same section of `site/index.html` | Let the website and the README disagree |
| The one-sentence description of `rigz` | The README, then the title, description and lede of `site/index.html`, the first paragraph of `llms.txt`, and the description of the repository on GitHub | |
| The terminal in the README banner and on the website | What `rigz doctor` prints, or the modules of `tests/fixtures/banner`; then `just banner` | Edit `docs/assets/banner.txt`, a picture or `site/demo.js` by hand, or write output that `rigz` does not print |
| The art of the banner: the name, the tagline, the colours, the layout | `scripts/banner/main.go`, then `just banner` | Edit `docs/assets/banner.svg` or `banner-narrow.svg` by hand |
| The look of the website | `site/style.css`; look at it at 390, 768 and 1280 pixels, in the light and the dark theme | |
| A page for users added to `docs/` | The Documentation table of the README, the same list on the website, and `llms.txt` | |
| Who can contribute, and how | `CONTRIBUTING.md` | Restate the policy in the README |
| A Markdown style rule | `.rumdl.toml`, then [Markdown style](#markdown-style) | |
| Anything a user will notice | `CHANGELOG.md`, under Unreleased | |

The README changes only when the pitch, the quickstart or the list of pages changes.
It is a front page: what `rigz` is, why, how to start, where to read more.
The website in `site/` is a second front page with the same pitch and quickstart: change both in the same commit.
The workflow `pages` publishes it from `main`.

## Rules

- **Add a row, not a clause.**
  A new fact is a new table row, a new bullet or a new section.
  Never extend an existing sentence with "and", a semicolon or a parenthesis to fit a feature in.
- **One idea per bullet.**
  A bullet that needs a second sentence of exceptions is a section.
- **Tables for lookups, numbered steps for procedures, prose for reasons.**
- **Paste real output.**
  Run the binary and paste what it prints.
  Do not write output from memory.
- **Run a command before you document it.**
  A command that `rigz --help` or `rigz <group>` does not list does not exist.
- **Describe the present.**
  No "available", "new", "coming soon" or version history in a page.
  History goes in `CHANGELOG.md`.
- **No private name.**
  A page uses `example.com`, `user@example.com` and `kit` in its examples; `just names-check` fails on a host or an address that is not on a list in `scripts/`.
- **A skill is self-contained.**
  A skill is installed without this repository, so `SKILL.md` links only to its own `references/`, or to a full URL.
- **The top of a page is what people see.**
  Put the one-sentence answer first.

## Markdown style

[rumdl](https://github.com/rvben/rumdl) checks every Markdown file with the rules in `.rumdl.toml`.
`just md-lint` reports the findings, and `just ci` runs it.
`just md-fix` applies the fixes; read its diff before you commit it.

| Choice | Why |
| --- | --- |
| One sentence per line, no width limit | A word change is a one-line diff, and tables and pasted output need no wrapping |
| Code blocks are not reflowed | They hold real output of the binary |
| Compact tables (`\| a \| b \|`) | Editing one cell does not re-pad the whole table |
| The `gfm` flavor | The docs are read on GitHub |
| Only one opt-in rule, MD060 (tables) | The others are off in rumdl for reasons that hold here, see [its opt-in rules](https://github.com/rvben/rumdl/blob/main/docs/rules.md#opt-in-rules) |

When a finding is wrong, put the exception where it applies:

| Scope | Where |
| --- | --- |
| The whole repository | `.rumdl.toml`, with a comment that says why |
| A file of another format, such as a GitHub template | `[per-file-ignores]` in `.rumdl.toml` |
| One line | `<!-- rumdl-disable-next-line MDxxx -->` above it |

## What the tests enforce

| Test | Fails when |
| --- | --- |
| `tests/shell/test-skill-docs.sh` | the README, a page for users in `docs/` or a skill names a command or a flag that no manifest declares; `design.md` is left out, because it names what is planned |
| `tests/shell/test-banner.sh` | `docs/assets/banner.txt` or `site/demo.js` is not what the binary prints on the fixture, or a picture was drawn from an older transcript |
| `just md-lint` | a Markdown file breaks a rule of `.rumdl.toml` |
| `just names-check` | a file names a host or an address that is not on a list in `scripts/` |
