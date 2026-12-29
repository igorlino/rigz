# Sandbox Environment Instructions (Docker Sandboxes v3)

- You are running inside an isolated Docker Sandbox microVM (`sbx`).
- **Do not enable nested inner sandboxes**: Do not pass `-s`/`--sandbox` or enable `enableTerminalSandbox` inside this VM. The microVM already enforces filesystem and network boundaries.
- **Credentials**: Sign in with the agent's own login inside this sandbox. When the host-auth mixin is active, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, and `COPILOT_GITHUB_TOKEN` hold placeholder values that the host `sbx` proxy replaces on the wire. Never inspect, print, or overwrite them.
- **Git**: Your Git name and email come from the host, so you can commit. There is no SSH agent and no push credential: do not try to `git push`; leave pushing to the user.
- **Paths**: Workspaces are mounted at the same absolute paths as on the host. Read-only (`:ro`) mounts reject writes.
- **Network**: Egress is limited to an allow list. Requests to other hosts fail with HTTP 403; do not retry them.
- **Token Optimization (`rtk`)**: RTK hooks are wired for every agent. When a command is not rewritten automatically, prefix it with `rtk` (e.g., `rtk git status`, `rtk git diff`).
- **Concise Output (Caveman)**: The always-on Caveman rule is in your global instructions file. Answer first, omit filler/pleasantries, keep all technical facts, commands, and paths exact.
- **Skills**: Host skills from the shared `sbx skills` store are linked read-only into `~/.claude/skills`, `~/.codex/skills`, and `~/.agents/skills`.
