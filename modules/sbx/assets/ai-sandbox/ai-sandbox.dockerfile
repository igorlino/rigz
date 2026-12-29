# Docker Sandboxes (sbx) v3 workload image for Claude Code, OpenAI Codex, Google Antigravity CLI, and GitHub Copilot CLI.
# Paired with ai-sandbox.yaml in the same directory.

FROM docker/sandbox-templates:claude-code

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq ripgrep fd-find bat shellcheck unzip \
 && rm -rf /var/lib/apt/lists/*

# Pinned tool versions: bump them with `rigz sbx build -u` (rigz update -A runs it). sbx rebuilds the
# image whenever the kit content changes, so a bump is what refreshes every sandbox.
# Antigravity CLI has no npm package: it ships as a prebuilt tarball (same build as the Homebrew cask).
ARG CODEX_VERSION=0.174.0
ARG COPILOT_VERSION=1.0.121
ARG AGY_VERSION=1.5.25-4542227695927296
ARG RTK_VERSION=v1.3.0
ARG TARGETARCH
RUN npm install -g --ignore-scripts "@openai/codex@${CODEX_VERSION}" "@github/copilot@${COPILOT_VERSION}" \
 && npm cache clean --force \
 && case "${TARGETARCH:-$(dpkg --print-architecture)}" in \
      arm64) agy_path="linux-arm/cli_linux_arm64.tar.gz" ;; \
      amd64) agy_path="linux-x64/cli_linux_x64.tar.gz" ;; \
      *) echo "Unsupported architecture for Antigravity CLI" >&2; exit 1 ;; \
    esac \
 && curl -fsSL "https://storage.googleapis.com/antigravity-public/antigravity-cli/${AGY_VERSION}/${agy_path}" \
      | tar -xz -C /usr/local/bin antigravity \
 && ln -sf /usr/local/bin/antigravity /usr/local/bin/agy

# Install rtk under the non-root agent user (UID 1000) from the pinned release's own installer,
# which verifies the release checksum
USER agent
RUN curl -fsSL "https://raw.githubusercontent.com/rtk-ai/rtk/${RTK_VERSION}/install.sh" | RTK_VERSION="${RTK_VERSION}" sh \
 && mkdir -p /home/agent/.config/rtk \
 && printf '[telemetry]\nenabled = false\n' > /home/agent/.config/rtk/config.toml
ENV PATH="/home/agent/.local/bin:${PATH}"
ENV RTK_TELEMETRY_DISABLED=1
# The microVM is the sandbox: turn off Antigravity's nested terminal sandbox (agy reads only this setting)
RUN mkdir -p /home/agent/.gemini/antigravity-cli \
 && printf '{\n  "enableTerminalSandbox": false\n}\n' > /home/agent/.gemini/antigravity-cli/settings.json

USER root
RUN if [ -x /home/agent/.local/bin/rtk ]; then ln -sf /home/agent/.local/bin/rtk /usr/local/bin/rtk; fi

# Entrypoint wrapper: waits for lifecycle startup env, matches agy's modelProvider to GEMINI_API_KEY, and execs the agent
COPY --chmod=755 sbx-agent.sh /usr/local/bin/sbx-agent

# Always-on Caveman rule in each agent's global instructions. caveman.md mirrors
# get_caveman_rule_body in modules/ai-caveman/caveman.sh (a unit test guards drift).
# sbx keeps these files and adds its own managed guidance section beside the rule.
COPY --chown=agent:agent caveman.md /home/agent/.claude/rules/caveman.md
COPY --chown=agent:agent caveman.md /home/agent/.codex/AGENTS.md
COPY --chown=agent:agent caveman.md /home/agent/.gemini/AGENTS.md
COPY --chown=agent:agent caveman.md /home/agent/.copilot/copilot-instructions.md

# Wire RTK hooks for all four agents (same targets as rigz ai rtk -i on the host)
USER agent
RUN cd /home/agent \
 && rtk init -g --auto-patch </dev/null \
 && rtk init -g --codex </dev/null \
 && rtk init -g --agent antigravity </dev/null \
 && rtk init -g --copilot </dev/null

ENTRYPOINT ["sbx-agent"]
CMD []
