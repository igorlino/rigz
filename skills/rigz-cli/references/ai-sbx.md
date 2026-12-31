# `rigz ai` & `rigz sbx` — AI Agents, Sandboxing, Token Optimization

Supports **Claude Code** (`claude`), **OpenAI Codex CLI** (`codex`), **Google Antigravity CLI** (`agy`), and **GitHub Copilot CLI** (`copilot`).

## Launch Shims (`~/.local/bin`, installed by `rigz setup`)

Run mode forwards unknown flags (`--resume`, `-p '...'`, `--model`) to the agent without `--`.

```bash
s-claude -d ../shared-lib:ro --resume # Seatbelt; :ro dir write-protected
s-codex -P workspace-write -d ../lib:ro
s-agy -d ../lib                       # agy --sandbox; :ro NOT enforced (use sbx-agy)
s-copilot -d ../lib                   # copilot --sandbox; :ro NOT enforced (use sbx-copilot)
sbx-claude -d ../shared-lib:ro        # Docker Sandbox microVM
sbx-agy -d ../shared-lib:ro -p 'audit cross-repo API usage'
dc-claude                             # inside the dev container of the project; sign in there once
dc-codex --rebuild                    # remove the container and build it again
```

## `rigz ai <agent>`

No flags opens the usage dashboard (`-p` prints the URL). `-c` checks the binary, sandbox config, and sbx status.

| Flag | Meaning |
| --- | --- |
| `-r` | Launch in `$PWD` with the persisted sandbox default |
| `-s <mode>` | On-demand sandbox: `none`, `seatbelt`, `docker` (same as `sbx`), `sbx`; `devcontainer` starts the agent inside the dev container of the project (no `-d`) |
| `--rebuild` | With `-s devcontainer`: remove the container and build it again |
| `-S <mode>` | Persist the default (`enableTerminalSandbox` for agy, `sandbox.enabled` for copilot) |
| `-P <profile>` | Codex only: `read-only`, `workspace-write`, `danger-full-access` |
| `-l`, `-m <method>`, `-L` | Codex only: sign in (`device` default, `browser`, `key` from 1Password) or out; skips when signed in |
| `-d <path[:ro]>` | Extra directory, repeatable; wired as `--add-dir` |
| `-n` | Dry run: print the resolved command |

```bash
rigz ai claude -s seatbelt -d ../lib:ro
rigz ai codex -s seatbelt -P workspace-write -d ../lib:ro
rigz ai codex -l                        # device-code sign-in (works over SSH); -c shows auth status
rigz ai codex -l -m key                 # API key from op://Private/OpenAI API/credential
rigz ai agy -S seatbelt -c              # persist and verify the agy terminal sandbox
rigz ai copilot -s none -d ../repo-b    # trusted session, no sandbox
rigz ai claude -n -s sbx -d ../lib:ro   # show what would run
```

## RTK, Caveman, Skills

```bash
rigz ai rtk -i -S -d                    # install rtk, wire hooks for all four agents, disable telemetry
rigz ai rtk -s                          # version, telemetry, gain metrics
rigz ai caveman -i -s                   # install Caveman rules for all agents and check status
rigz ai skills -i -c                    # sync and validate bundled and external skills (~/.agents, the ~/.claude link, Codex duplicates, sbx store)
rigz ai skills -i -s biometric-1password # install one external skill (modules/ai-skills/data/external-skills.json) with npx skills add
rigz ai skills -l                         # also names the whole repositories of the list: every skill of each installs, new ones too
rigz ai skills -c -s rigz-cli             # validate one skill
rigz ai skills -p                         # remove the external skills that left the list or their repository, after a question (exit 3 without a terminal)
rigz ai skills -p -y                      # the same without the question (ask the user first)
rigz ai mcp -p                            # uninstall the MCP bundles that left the list, after a question (exit 3 without a terminal)
rigz ai skills -a <repo>                # add a community skill via npx skills add
```

Each of `rtk`, `caveman`, and `skills` takes `-u` to uninstall.

## Optional MCP bundles (`rigz ai mcp`)

A bundle pins an npm MCP server, registers it globally for every installed agent (through a pinned `add-mcp`), fetches its assets, and installs its skill. Bundles live in `modules/ai-mcp/data/mcp.json`; nothing installs them by default.

```bash
rigz ai mcp                             # list bundles and where each is registered
rigz ai mcp -i -y camoufox              # stealth Firefox browsing; downloads about 1.3 GB to ~/Library/Caches/camoufox
rigz ai mcp -i -y -m container camoufox # the same server in a hardened container behind an egress firewall (needs Docker)
rigz ai mcp -c -t camoufox              # check pins, browser, skill; live headless browse of example.com
rigz ai mcp -u -P camoufox              # remove from every agent config, remove the skill and the browser
rigz ai mcp -U -n                       # report newer releases; change nothing
rigz ai mcp -U camoufox                 # bump pins in modules/ai-mcp/data/mcp.json and print a review; commit, then:
rigz ai mcp -s                          # re-apply modules/ai-mcp/data/mcp.json to installed bundles that drifted
```

Upgrades are two steps on purpose. `-U` edits the tracked `modules/ai-mcp/data/mcp.json` (version, npm integrity, browser pin) and prints what changed. You review and commit it, and `-s` applies it. `rigz update ai-mcp` runs `-U -n` and `-s` only, so it never installs a release nobody reviewed.

`-m container` keeps the browser away from this machine's files and network: use it for any address you do not trust. It pulls an image of about 950 MB, pinned by digest in `modules/ai-mcp/data/mcp.json`, runs the skill's own check that a private address is blocked, and registers nothing when that check fails. An installed bundle keeps its mode on `-s`; `-i -m host` switches back. `-s` also prepares the images again when the `camoufox-assistant` skill has a newer version (the firewall image is built from the skill's files), and removes the image and the firewall image it replaced. `-U` moves the image pin with the bundle's version (it reads a digest from the registry and pulls nothing); when the tag of the same version gives another digest it changes nothing and exits 1, because only a person can tell a rebuild from a tampered image. `container.platform` in `modules/ai-mcp/data/mcp.json` names the platform of an image with one build, so an Apple Silicon Mac pulls that build and runs it emulated; `-U` refuses a release with no build for it, and `-c` reports a registration that does not name it (fix with `-s`). In container mode no browser window can open, so `headless` is not needed.

`rigz sbx doctor` reports whether `sbx` is signed in to Docker. `sbx login` needs a terminal of the person: the doctor says to run it yourself.

Restart running agents after `-i` or `-u`. The bundle installs the `camoufox-assistant` skill (an external skill from `igorlino/agent-skills`); load it before browsing. If the Camoufox tools are missing, the fix on this workstation is `rigz ai mcp -i camoufox`, not the generic install that skill describes. Pass `headless: true` on every call, so no browser window opens on the desktop; that skill does not say so for macOS.

## `rigz sbx` — Docker Sandbox microVMs

Agents sign in inside the VM by default. `rigz sbx run` starts `agy` unless `-a` is given.

```bash
rigz sbx doctor                         # Docker, sbx, OCI buildx builder, sbx diagnose, network policy
rigz sbx kit-builder                    # create the OCI-capable buildx builder (sbx-kits)
rigz sbx run -a claude -d ../shared:ro  # start or re-attach; -d is mounted in the VM and passed to the agent
rigz sbx run -a claude -Y               # skip permission prompts (the microVM is the boundary)
rigz sbx run -a agy -b                  # Docker's built-in antigravity kit (no image build, no RTK/Caveman)
rigz sbx run -a codex -e KEY=VAL        # pass an env var into the sandbox
rigz sbx build -u                       # bump pinned agent and RTK versions (rigz update only reports newer ones, like -u -n)
rigz sbx verify -a agy                  # headless check: mounts, agent, RTK, Caveman, skills, git identity, network
rigz sbx stop -a all                    # stop this repo's sandboxes, keep state
rigz sbx clean -a all                   # remove this repo's sandboxes and free their 10 GiB volumes
rigz sbx prune -a -f                    # remove all stopped sandboxes machine-wide (no -f = dry run)
```

### Host-held credentials (`-H`)

Stored with `sbx secret` and swapped in by the host proxy; they never enter the VM.

| Agent | `-m` | Credential |
| --- | --- | --- |
| claude | `key` / `token` | Console API key / `claude setup-token` subscription token |
| claude | none stored | `/login` in the VM; OAuth tokens held on the host |
| codex | `key` / `oauth` | OpenAI API key / ChatGPT sign-in on the host (use with `-b`) |
| agy | `key` | Gemini API key |
| copilot | `key` / `gh` | Fine-grained PAT / `gh auth token` |

```bash
rigz sbx setup -a claude -m token -r 'op://Private/Claude Code token/credential'
rigz sbx setup -a copilot -m gh
rigz sbx setup -l                       # list stored secrets and bindings
rigz sbx setup -a copilot -x            # remove a stored secret and binding
rigz sbx run -a claude -H
```

Inside the VM: no `git push` credentials, egress limited to an allow list (HTTP 403 otherwise, do not retry), and no nested `-s` sandboxes.

## Sandboxed skill evaluation (`rigz ai skill-eval`)

Run NVIDIA SkillEvaluator on one skill inside Docker, so its dependencies never touch the host.
Run NVIDIA SkillEvaluator on one skill inside Docker, so its Python and scanner dependencies never touch the host.

| Command | Scope | Purpose |
| --------- | ------- | --------- |
| `rigz ai skill-eval [skill-dir\|folder\|repo] [-l] [-o <dir>] [-j] [-R]` | `$PWD` (reports) | Run static Tier 1 checks. Skill mounted read-only, no network, read-only root, all capabilities dropped. `-l` adds Tier 2 and LLM checks |
| `rigz ai skill-image [-r] [-s] [-L <x.y.z>] [-S <x.y.z>] [-x]` | Host Docker | Build (default), rebuild (`-r`), inspect (`-s`), relock to a SkillEvaluator version (`-L`, optional SkillSpector pin `-S`), or remove (`-x`) the `rigz-skillevaluator:latest` image. Dependencies are installed with `--require-hashes` and the base image is pinned by digest |

### Usage

```bash
rtk rigz ai skill-eval ~/.claude/skills/my-skill          # static checks, offline, reports in ./skill-eval-reports
rtk rigz ai skill-eval ./my-skill -o /tmp/reports         # choose the report directory
op run -- rigz ai skill-eval -l ./my-skill                # LLM tiers, credentials resolved from 1Password
```

- The output is a triage summary, not the CLI's raw view: gate and publication status, quality score, **BLOCKING** errors (failed validators), then findings bucketed as **FIX**, **REVIEW** (context decides, e.g. a skill that audits other skills), **CONVENTION** (optional) and **MINOR**. Bucket rules live in `modules/skill-eval/data/skill-eval-triage.json`; edit it to waive a known false positive with a stated reason.
- With no path it scans the current directory, so `rigz ai skill-eval` inside a repo evaluates every skill in it (`SKILL.md` up to 6 levels deep; `.git`, `node_modules` and venvs skipped; symlinked copies evaluated once). Pass a folder or repo path to scan elsewhere. Each skill is mounted alone, so a link that leaves the skill folder reports as a dead link. Several skills give a single table (skill, gate, grade, score, blocking, fix, review, path); `-j` returns `{schema, folder, skills[]}`. The exit code is the worst result. Add `--raw` only for one skill.
- Reports default to `~/.local/state/rigz/modules/skill-eval/<skill>/<UTC stamp>/` (newest 10 kept, `latest` symlink); an explicit `-o` is used as given and never pruned.
- The summary separates **BLOCKING** (a check failed) from **INCOMPLETE** (a scanner could not finish, so the skill is neither proven good nor bad; the gate reads `incomplete`). SkillSpector's "incomplete analysis (partial)" is the usual cause: it reads backticked names such as `commands.json` as files missing from the skill. That is a scanner coverage gap, not a skill defect, and nothing upstream waives it.
- `-l` adds the LLM security analysis (SkillSpector). It sends the skill text to a model, so it is off by default. Model choice: your own provider variables win (`SKILL_EVAL_LLM_PROVIDER`, `*_API_KEY`); then `GEMINI_API_KEY` (or `GOOGLE_API_KEY`) selects Gemini through Google's OpenAI-compatible endpoint (`gemini-3.1-pro-preview`, override with `SKILL_EVAL_LLM_MODEL`). Without either, `-l` exits 2. Haiku models are refused: set `SKILL_EVAL_LLM_MODEL` to a larger model. Keep the key out of the command line: export it in your shell or read it with `op read`.
  - **Tier 2 (dedup, similarity)** is not part of `-l`: it needs an embeddings provider.
- Known scanner false positives are labeled in the **REVIEW** bucket rather than suppressed. If you later need a green CI gate, upstream offers `skillspector baseline` and `--skillspector-baseline`; a baseline cannot clear a coverage gap.
- `-j` prints the same summary as JSON (agents); `-R` prints the CLI's own terminal report. Full JSON and HTML reports are always written to the report directory.
- Read the gate and the quality grade separately: a skill can grade B and still fail the gate. `Publication: incomplete` is expected while Tier 2 and Tier 3 have not run.
- Unknown flags are forwarded to `skillevaluator validate`.
- The exit code is the container's: `1` means the skill failed validation, `2` is a usage error.
- `eval` builds the image on first use; the build is the only step that needs the network.
- `-l` forwards provider variables (`NVIDIA_API_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `SKILL_EVAL_LLM_*`, AWS) by name; values never reach the command line.
- Tier 3 (live agent runs) is not supported: it needs a Docker socket.
