# Shared base image for isolated agentic software development.
# Build once and reuse across projects:
#   docker build -t agentic-work-base:latest ./base-image
#
# Includes:
#   - Core CLI tools: git, curl, jq, ripgrep, fd, just, tmux
#   - Node.js 22 LTS (required for @openai/codex and common JS tooling)
#   - Herdr (multi-agent terminal runtime & orchestration)
#   - taskmd (driangle/taskmd local-first markdown task CLI + web dashboard)
#   - Coding agent CLIs: agy (Antigravity CLI), claude (Claude Code), codex (OpenAI Codex)
#   - Curated obra/superpowers skills in /opt/agent-skills

FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
ARG USERNAME=dev
ARG USER_UID=1001
ARG USER_GID=1001
ARG NODE_MAJOR=22
ARG SUPERPOWERS_REF=main

# 1. Core OS packages & developer utilities
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash-completion \
    ca-certificates \
    curl \
    fd-find \
    git \
    gnupg \
    jq \
    less \
    locales \
    openssh-client \
    procps \
    ripgrep \
    sudo \
    tar \
    tmux \
    unzip \
    xz-utils \
    && locale-gen en_US.UTF-8 \
    && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

ENV LANG=en_US.UTF-8
ENV LC_ALL=en_US.UTF-8

# 2. Node.js LTS (for @openai/codex and JS-based dev tools) + GitHub CLI (`gh`)
RUN mkdir -p /etc/apt/keyrings \
    && curl -fsSL "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" \
       | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg \
    && echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
       > /etc/apt/sources.list.d/nodesource.list \
    && curl -fsSL "https://cli.github.com/packages/githubcli-archive-keyring.gpg" \
       -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
       > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends nodejs gh \
    && rm -rf /var/lib/apt/lists/*

# 3. Install `just` (deterministic verification command runner)
RUN ARCH="$(dpkg --print-architecture)" \
    && case "$ARCH" in \
         amd64) JUST_TARGET="x86_64-unknown-linux-musl" ;; \
         arm64) JUST_TARGET="aarch64-unknown-linux-musl" ;; \
         *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;; \
       esac \
    && JUST_URL="$(curl -fsSL https://api.github.com/repos/casey/just/releases/latest \
       | jq -r --arg t "$JUST_TARGET" '.assets[] | select(.name | contains($t) and endswith(".tar.gz")) | .browser_download_url' \
       | head -n 1)" \
    && test -n "$JUST_URL" \
    && curl -fsSL "$JUST_URL" | tar -xz -C /usr/local/bin just \
    && chmod +x /usr/local/bin/just

# 4. Install `taskmd` (driangle/taskmd — prebuilt release binary incl. web dashboard)
RUN ARCH="$(dpkg --print-architecture)" \
    && case "$ARCH" in \
         amd64|arm64) ;; \
         *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;; \
       esac \
    && TASKMD_URL="$(curl -fsSL https://api.github.com/repos/driangle/taskmd/releases/latest \
       | jq -r --arg arch "$ARCH" '.assets[] | select(.name | endswith("-linux-" + $arch + ".tar.gz")) | .browser_download_url' \
       | head -n 1)" \
    && test -n "$TASKMD_URL" \
    && mkdir -p /tmp/taskmd \
    && curl -fsSL "$TASKMD_URL" | tar -xz -C /tmp/taskmd \
    && TASKMD_BIN="$(find /tmp/taskmd -type f -name 'taskmd*' | head -n 1)" \
    && test -n "$TASKMD_BIN" \
    && install -m 0755 "$TASKMD_BIN" /usr/local/bin/taskmd \
    && rm -rf /tmp/taskmd

# 5. Install OpenAI Codex CLI globally
RUN npm install -g @openai/codex \
    && npm cache clean --force

# 6. Install curated obra/superpowers skills into /opt/agent-skills
#    We keep the engineering craft skills and exclude the planning/subagent/review skills
#    that are intentionally replaced by repo-level taskmd + Herdr skills.
RUN git clone --depth 1 --branch "${SUPERPOWERS_REF}" \
        https://github.com/obra/superpowers.git /opt/superpowers \
    && mkdir -p /opt/agent-skills \
    && for skill in \
         using-superpowers \
         brainstorming \
         test-driven-development \
         systematic-debugging \
         verification-before-completion \
         receiving-code-review \
         using-git-worktrees \
         finishing-a-development-branch \
         writing-skills; do \
         if [ -d "/opt/superpowers/skills/${skill}" ]; then \
           ln -sfn "/opt/superpowers/skills/${skill}" "/opt/agent-skills/${skill}"; \
         else \
           echo "WARNING: expected superpowers skill not found: ${skill}" >&2; \
         fi; \
       done

# 7. Create non-root developer user
RUN groupadd --gid "${USER_GID}" "${USERNAME}" \
    && useradd --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USERNAME}" \
    && echo "${USERNAME} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${USERNAME}" \
    && chmod 0440 "/etc/sudoers.d/${USERNAME}"

# 8. Install container runtime initializer (runs on postCreate to populate mounted volumes)
COPY agent-container-init.sh /usr/local/bin/agent-container-init
RUN chmod +x /usr/local/bin/agent-container-init

USER "${USERNAME}"
WORKDIR "/home/${USERNAME}"

ENV PATH="/home/${USERNAME}/.local/bin:${PATH}"
# Keep all Claude Code config/auth inside the single mounted ~/.claude volume
ENV CLAUDE_CONFIG_DIR="/home/${USERNAME}/.claude"

# 9. Install user-scoped agent CLIs and Herdr (all install into ~/.local/bin)
RUN curl -fsSL https://herdr.dev/install.sh | sh \
    && curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && curl -fsSL https://claude.ai/install.sh | bash

# Verify all core binaries are resolvable on PATH during image build
RUN command -v gh && command -v herdr && command -v taskmd && command -v just \
    && command -v agy && command -v claude && command -v codex

# Pre-create mountpoint directories owned by dev so named Docker volumes inherit dev ownership
RUN mkdir -p \
    "/home/${USERNAME}/.gemini/antigravity-cli" \
    "/home/${USERNAME}/.gemini/config/skills" \
    "/home/${USERNAME}/.claude/skills" \
    "/home/${USERNAME}/.codex" \
    "/home/${USERNAME}/.agents/skills" \
    "/home/${USERNAME}/.local/share/bash-history"

CMD ["bash"]
