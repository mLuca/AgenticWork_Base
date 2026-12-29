# Shared base image for isolated agentic software development.
# Build once and reuse across projects:
#   .\scripts\build-base-image.ps1   (Windows)
#   ./scripts/build-base-image.sh    (WSL / Linux / macOS)
#
# Includes:
#   - Core CLI tools: git, gh, curl, jq, ripgrep, fd, just, shellcheck, tmux
#   - Node.js 22 LTS + pinned @openai/codex
#   - Pinned + SHA256-verified `just`, `driangle/taskmd`, `hadolint`, and `bats`
#   - Herdr, Antigravity CLI (agy), and Claude Code (installed via official vendor installers)
#   - Commit-pinned curated `obra/superpowers` craft skills in /opt/agent-skills
#
# Security notes:
#   - Non-root `dev` user (UID/GID 1000) with NO runtime sudo.
#   - core.hooksPath=.githooks is scoped by includeIf rules in /etc/gitconfig (see ADR-0009).
#   - Sets AGENTIC_WORK_CONTAINER=1 so autonomous launch scripts refuse to run on a host.

# Pinned by OCI index digest (covers linux/amd64 and linux/arm64). Dependabot's `docker` ecosystem
# proposes digest bumps; bump base-image/VERSION in the same PR (CI enforces this).
FROM ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ARG DEBIAN_FRONTEND=noninteractive
# hadolint ignore=DL3064
ARG USERNAME=dev
# UID/GID 1000 matches the default first user on native Linux / WSL2 hosts, so bind-mounted
# workspaces are writable. Ubuntu's stock `ubuntu` user (also 1000) is removed in step 9.
ARG USER_UID=1000
ARG USER_GID=1000
ARG NODE_MAJOR=22

# Pinned tool versions & checksums (direct release URLs avoid GitHub API rate limits)
ARG JUST_VERSION=1.59.0
ARG JUST_SHA256_AMD64=409044617b6f06517c1035e55ca38c8c856ff8b650e41bc2aa1ef82d5903a23e
ARG JUST_SHA256_ARM64=23871b1702bfd550fb5f901778fd4290ecf2ee034a45a889fbe96d89b188086d

ARG TASKMD_VERSION=0.8.1
ARG TASKMD_SHA256_AMD64=4a626abe0e60d6ba2a0c4eddf52cd2de55047ea9850b07df6d3509634c80352f
ARG TASKMD_SHA256_ARM64=bfaf036ed46276873589b38a03983f7ec5abc8e26453a90ae8e35cddf088276a

ARG HADOLINT_VERSION=2.15.1
ARG HADOLINT_SHA256_AMD64=c7187db94eeeeca956519a6af171adc31453941a1e777961f6e680f697c8c507
ARG HADOLINT_SHA256_ARM64=f6198ef8090f404dbb771abfee086eb8c48ac177f30da7fd3510aca35b344b5d

# bats-core publishes no release binaries; this pins the tag's source archive.
ARG BATS_VERSION=1.14.0
ARG BATS_SHA256=bb537b70b15b732f6d8827dd6578e3d8ce166636ce1f18ea9a074184fcce9177

ARG CODEX_VERSION=0.172.0
ARG SUPERPOWERS_REF=22f0b463e7a5e579904dd6211a520321035526f7

# 1. Core OS packages & developer utilities (intentionally no sudo at runtime)
# hadolint ignore=DL3008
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
    shellcheck \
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
# hadolint ignore=DL3008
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

# 3. Install pinned + SHA256-verified `just`
RUN ARCH="$(dpkg --print-architecture)" \
    && case "$ARCH" in \
         amd64) JUST_TARGET="x86_64-unknown-linux-musl"; JUST_SHA="${JUST_SHA256_AMD64}" ;; \
         arm64) JUST_TARGET="aarch64-unknown-linux-musl"; JUST_SHA="${JUST_SHA256_ARM64}" ;; \
         *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;; \
       esac \
    && JUST_ARCHIVE="just-${JUST_VERSION}-${JUST_TARGET}.tar.gz" \
    && curl -fsSL "https://github.com/casey/just/releases/download/${JUST_VERSION}/${JUST_ARCHIVE}" -o "/tmp/${JUST_ARCHIVE}" \
    && echo "${JUST_SHA}  /tmp/${JUST_ARCHIVE}" | sha256sum -c - \
    && tar -xzf "/tmp/${JUST_ARCHIVE}" -C /usr/local/bin just \
    && chmod 0755 /usr/local/bin/just \
    && rm -f "/tmp/${JUST_ARCHIVE}" \
    && /usr/local/bin/just --version

# 4. Install pinned + SHA256-verified `taskmd` (driangle/taskmd incl. web dashboard)
# `shell=/bin/bash` keeps hadolint's ShellCheck from flagging the bash arrays below as POSIX sh.
# hadolint shell=/bin/bash
RUN ARCH="$(dpkg --print-architecture)" \
    && case "$ARCH" in \
         amd64) TASKMD_SHA="${TASKMD_SHA256_AMD64}" ;; \
         arm64) TASKMD_SHA="${TASKMD_SHA256_ARM64}" ;; \
         *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;; \
       esac \
    && TASKMD_ARCHIVE="taskmd-v${TASKMD_VERSION}-linux-${ARCH}.tar.gz" \
    && curl -fsSL "https://github.com/driangle/taskmd/releases/download/v${TASKMD_VERSION}/${TASKMD_ARCHIVE}" -o "/tmp/${TASKMD_ARCHIVE}" \
    && echo "${TASKMD_SHA}  /tmp/${TASKMD_ARCHIVE}" | sha256sum -c - \
    && mkdir -p /tmp/taskmd \
    && tar -xzf "/tmp/${TASKMD_ARCHIVE}" -C /tmp/taskmd \
    && mapfile -t TASKMD_CANDIDATES < <(find /tmp/taskmd -maxdepth 2 -type f -perm /111 \( -name 'taskmd' -o -name 'taskmd-linux-*' \)) \
    && if [ "${#TASKMD_CANDIDATES[@]}" -ne 1 ]; then \
         echo "ERROR: Expected exactly 1 taskmd executable, found ${#TASKMD_CANDIDATES[@]}:" >&2; \
         ls -laR /tmp/taskmd >&2; \
         exit 1; \
       fi \
    && install -m 0755 "${TASKMD_CANDIDATES[0]}" /usr/local/bin/taskmd \
    && rm -rf /tmp/taskmd "/tmp/${TASKMD_ARCHIVE}" \
    && /usr/local/bin/taskmd --version

# 5. Install pinned + SHA256-verified `hadolint` (so local template checks match CI)
RUN ARCH="$(dpkg --print-architecture)" \
    && case "$ARCH" in \
         amd64) HADOLINT_ASSET="hadolint-linux-x86_64"; HADOLINT_SHA="${HADOLINT_SHA256_AMD64}" ;; \
         arm64) HADOLINT_ASSET="hadolint-linux-arm64"; HADOLINT_SHA="${HADOLINT_SHA256_ARM64}" ;; \
         *) echo "Unsupported arch: $ARCH" >&2; exit 1 ;; \
       esac \
    && curl -fsSL "https://github.com/hadolint/hadolint/releases/download/v${HADOLINT_VERSION}/${HADOLINT_ASSET}" -o /tmp/hadolint \
    && echo "${HADOLINT_SHA}  /tmp/hadolint" | sha256sum -c - \
    && install -m 0755 /tmp/hadolint /usr/local/bin/hadolint \
    && rm -f /tmp/hadolint \
    && /usr/local/bin/hadolint --version

# 6. Install pinned + SHA256-verified `bats` (bats-core, architecture-independent bash)
RUN curl -fsSL "https://github.com/bats-core/bats-core/archive/refs/tags/v${BATS_VERSION}.tar.gz" -o /tmp/bats.tar.gz \
    && echo "${BATS_SHA256}  /tmp/bats.tar.gz" | sha256sum -c - \
    && mkdir -p /tmp/bats \
    && tar -xzf /tmp/bats.tar.gz -C /tmp/bats --strip-components=1 \
    && /tmp/bats/install.sh /usr/local \
    && rm -rf /tmp/bats /tmp/bats.tar.gz \
    && /usr/local/bin/bats --version

# 7. Install pinned OpenAI Codex CLI globally
RUN npm install -g "@openai/codex@${CODEX_VERSION}" \
    && npm cache clean --force \
    && codex --version

# 8. Install commit-pinned curated obra/superpowers skills into /opt/agent-skills
#    Fails the build immediately if any expected skill directory is missing.
RUN mkdir -p /opt/superpowers /opt/agent-skills \
    && git -C /opt/superpowers init -q \
    && git -C /opt/superpowers remote add origin https://github.com/obra/superpowers.git \
    && git -C /opt/superpowers fetch --depth 1 origin "${SUPERPOWERS_REF}" \
    && git -C /opt/superpowers checkout -q FETCH_HEAD \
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
           echo "ERROR: expected superpowers skill not found: ${skill}" >&2; \
           exit 1; \
         fi; \
       done

# 9. Create non-root developer user (no sudo at runtime). Ubuntu images ship a stock `ubuntu`
#    user/group holding UID/GID 1000; remove it so `dev` can take 1000.
RUN if getent passwd ubuntu >/dev/null; then userdel --remove ubuntu; fi \
    && if getent group ubuntu >/dev/null; then groupdel ubuntu; fi \
    && groupadd --gid "${USER_GID}" "${USERNAME}" \
    && useradd --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USERNAME}"

# 10. Activate the tracked .githooks/ (pre-push guard) only for repositories under /workspaces/
#     (bind-mounted projects and their worktrees) and the Reviewer clones under /tmp/herdr-review/.
#     System config is root-owned, so agents cannot edit it (no runtime sudo), Dev Containers never
#     overwrite it with the host ~/.gitconfig, and the bind-mounted host .git/config stays untouched.
#     Other repositories cloned inside the container keep their own hooks. See ADR-0009.
RUN printf '%s\n' \
      '# Managed by base-image/Dockerfile: tracked .githooks/ for agent workspaces only (ADR-0009)' \
      '[core]' \
      '    hooksPath = .githooks' \
      > /etc/gitconfig-agentic-hooks \
    && git config --system includeIf.gitdir:/workspaces/.path /etc/gitconfig-agentic-hooks \
    && git config --system includeIf.gitdir:/tmp/herdr-review/.path /etc/gitconfig-agentic-hooks \
    && git config --system --list --show-origin

# 10b. Trust repositories under /workspaces/ despite their owner (tpl-015). Windows bind mounts report
#      every file as root-owned, so git refuses them as `dubious ownership` for `dev`. A global
#      ~/.gitconfig entry is lost when Dev Containers copy the host ~/.gitconfig over it after
#      post-create; the root-owned system config survives (VS Code only edits keys in it, ADR-0010).
#      The entry must be top level: git ignores safe.directory inside includeIf. A trailing `/*` is
#      a recursive prefix match since git 2.46 (project roots and their .worktrees/<name>), so the
#      build fails on an older git. Never a bare `*`: other repositories keep the ownership check.
RUN git_version="$(git --version | awk '{print $3}')" \
    && if [ "$(printf '%s\n' 2.46.0 "${git_version}" | sort -V | head -n 1)" != "2.46.0" ]; then \
         echo "git ${git_version} is older than 2.46: safe.directory '/workspaces/*' would not match" >&2; exit 1; \
       fi \
    && git config --system --add safe.directory '/workspaces/*' \
    && git config --system --list --show-origin

# 11. Install container runtime initializer (runs on postCreate to populate mounted volumes)
COPY agent-container-init.sh /usr/local/bin/agent-container-init
RUN chmod 0755 /usr/local/bin/agent-container-init

# 11b. Install the agents' deny rules as root-owned files, so agents can't edit them (ADR-0013). They are
#      rendered from .agents/guards.json by scripts/render-guards.sh --write, because this build context
#      has no access to the source. agy has no system-wide rules file: agent-container-init merges its
#      rules into the user settings.
COPY guards/claude-managed-settings.json /etc/claude-code/managed-settings.json
COPY guards/codex-requirements.toml /etc/codex/requirements.toml
COPY guards/agy-permissions.json /etc/agentic-work/agy-permissions.json
RUN chmod 0755 /etc/claude-code /etc/codex /etc/agentic-work \
    && chmod 0644 /etc/claude-code/managed-settings.json /etc/codex/requirements.toml \
         /etc/agentic-work/agy-permissions.json

USER "${USERNAME}"
WORKDIR "/home/${USERNAME}"

# Checked as `dev`: every rule file is a regular root-owned file that `dev` can read but not change, and
# neither can `dev` replace it in its directory. Codex refuses to start with an invalid requirements.toml,
# so `codex features list` (no login needed) fails the build then. Its throwaway CODEX_HOME keeps files
# out of ~/.codex, whose content would seed new volumes.
RUN for file in /etc/claude-code/managed-settings.json /etc/codex/requirements.toml \
         /etc/agentic-work/agy-permissions.json; do \
         dir="$(dirname "${file}")"; \
         if [ -L "${file}" ] || [ ! -f "${file}" ] || [ ! -r "${file}" ]; then \
           echo "ERROR: ${file} is not a readable regular file" >&2; exit 1; \
         fi; \
         for path in "${file}" "${dir}"; do \
           if [ "$(stat -c %U:%G "${path}")" != root:root ] || [ -w "${path}" ]; then \
             echo "ERROR: ${path} is not owned by root:root, or ${USERNAME} can write to it" >&2; exit 1; \
           fi; \
         done; \
       done \
    && codex_home="$(mktemp -d)" \
    && CODEX_HOME="${codex_home}" codex features list > /dev/null \
    && rm -rf "${codex_home}"

ENV PATH="/home/${USERNAME}/.local/bin:${PATH}"
# Keep all Claude Code config/auth inside the single per-project ~/.claude volume
ENV CLAUDE_CONFIG_DIR="/home/${USERNAME}/.claude"
# Portable marker checked by autonomous launch scripts (works across Docker, Podman, etc.)
ENV AGENTIC_WORK_CONTAINER=1

# 12. Install user-scoped agent CLIs and Herdr via official vendor installers
#     Tradeoff: these vendor bootstrap scripts are not hash-pinned; `agy` verifies its own
#     downloaded package checksum internally. Rebuild and tag a new image version to upgrade.
RUN curl -fsSL https://herdr.dev/install.sh | sh \
    && curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && curl -fsSL https://claude.ai/install.sh | bash

# Verify all core binaries are resolvable on PATH during image build
RUN command -v gh && command -v herdr && command -v taskmd && command -v just \
    && command -v shellcheck && command -v hadolint && command -v bats \
    && command -v agy && command -v claude && command -v codex

# Pre-create mountpoint directories owned by dev so named Docker volumes inherit dev ownership
RUN mkdir -p \
    "/home/${USERNAME}/.gemini/antigravity-cli" \
    "/home/${USERNAME}/.gemini/config/skills" \
    "/home/${USERNAME}/.claude/skills" \
    "/home/${USERNAME}/.codex" \
    "/home/${USERNAME}/.agents/skills" \
    "/home/${USERNAME}/.config/git" \
    "/home/${USERNAME}/.local/share/bash-history"

CMD ["bash"]
