# rigz agents (dev container Feature)

Keeps the sign-in and the settings of Claude Code, Codex, Copilot CLI and Antigravity CLI in volumes of the container.
A rebuild of the container keeps them, so you sign in once for each project.

`dc-claude`, `dc-codex`, `dc-copilot` and `dc-agy` of [`rigz`](https://github.com/igorlino/rigz) add this Feature themselves when they start the container.
Name it in `devcontainer.json` when another tool builds the container too, such as an editor:

```json
{
  "features": {
    "ghcr.io/igorlino/rigz/rigz-agents:0": {}
  }
}
```

The Feature installs no agent.
The Feature [`rigz`](../rigz) does, or the image.

## What it does

1. It mounts one volume for each agent: `/var/lib/rigz-agents/claude`, `/var/lib/rigz-agents/codex`, `/var/lib/rigz-agents/copilot` and `/var/lib/rigz-agents/agy`.
   The name of a volume ends with the id of the container, so each project and each worktree has its own.
1. It gives the four folders to the user of the container.
1. It sets `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `COPILOT_HOME` to the folders of those three agents.
1. It makes `~/.claude`, `~/.codex`, `~/.copilot` and, for Antigravity, `~/.gemini` links to them.
   What is in such a folder already moves into the volume.

## What to know

- The agent can read its own sign-in, and so can every program that runs as the user of the container.
  A container is not a boundary for code that you do not trust: for that, use a microVM (`sbx-claude`).
- A volume that exists keeps its content when the image changes.
  After a rebuild, the settings and the skills are the ones of the volume; `rigz setup` in the container writes the ones of the new version.
- The volumes stay when the container is removed.
  `docker volume ls --filter name=rigz-agents` lists them, and `docker volume rm <name>` removes one with its sign-in.
