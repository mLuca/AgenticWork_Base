#!/usr/bin/env bash
# Idempotent runtime initializer for AgenticWork devcontainers.
# Why this runs at container creation (not only in Dockerfile):
#   ~/.gemini, ~/.claude, and ~/.codex are mounted as per-project Docker volumes
#   so CLI auth survives container rebuilds while staying isolated between projects.
#   Mounting volumes masks files written into those directories at image build time,
#   so this script wires global skill symlinks, default container-safe settings,
#   Herdr integrations, and Git hooks at container startup.
set -euo pipefail

WORKSPACE_DIR="${1:-$(pwd)}"

echo "==> [agent-container-init] Wiring global curated Superpowers skills..."
mkdir -p \
  "${HOME}/.agents/skills" \
  "${HOME}/.claude/skills" \
  "${HOME}/.gemini/config/skills" \
  "${HOME}/.gemini/antigravity-cli" \
  "${HOME}/.codex"

if [ -d /opt/agent-skills ]; then
  for skill_path in /opt/agent-skills/*; do
    [ -e "${skill_path}" ] || continue
    skill_name="$(basename "${skill_path}")"
    ln -sfn "${skill_path}" "${HOME}/.agents/skills/${skill_name}"
    ln -sfn "${skill_path}" "${HOME}/.claude/skills/${skill_name}"
    ln -sfn "${skill_path}" "${HOME}/.gemini/config/skills/${skill_name}"
  done
fi

echo "==> [agent-container-init] Ensuring container-safe default agent configs..."
# 1. Antigravity CLI (agy): disable nested Linux sandbox inside Docker; allow autonomous runs
#    with defense-in-depth deny rules matching Claude Code.
AGY_SETTINGS="${HOME}/.gemini/antigravity-cli/settings.json"
if [ ! -f "${AGY_SETTINGS}" ]; then
  cat > "${AGY_SETTINGS}" <<'EOF'
{
  "agentMode": "auto",
  "enableTerminalSandbox": false,
  "toolPermission": "always-proceed",
  "permissions": {
    "deny": [
      "command(git push --force)",
      "command(git push -f)",
      "command(gh repo delete)",
      "command(gh pr merge)",
      "command(rm -rf /)"
    ]
  }
}
EOF
fi

# 2. OpenAI Codex CLI: disable nested sandbox inside Docker; avoid interactive stalls.
CODEX_CONFIG="${HOME}/.codex/config.toml"
if [ ! -f "${CODEX_CONFIG}" ]; then
  cat > "${CODEX_CONFIG}" <<'EOF'
# Container-safe autonomous defaults (the devcontainer itself is the sandbox boundary)
approval_policy = "never"
sandbox_mode = "danger-full-access"
EOF
fi

echo "==> [agent-container-init] Installing Herdr agent integrations..."
if command -v herdr >/dev/null 2>&1; then
  for integration in antigravity-cli claude codex; do
    herdr integration install "${integration}" >/dev/null 2>&1 \
      || echo "    Note: 'herdr integration install ${integration}' skipped or already configured."
  done
fi

echo "==> [agent-container-init] Wiring workspace adapters in ${WORKSPACE_DIR}..."
if [ -d "${WORKSPACE_DIR}/.agents/skills" ]; then
  mkdir -p "${WORKSPACE_DIR}/.claude"
  # Replace stale plain-text Windows symlink artifacts if any exist
  if [ -e "${WORKSPACE_DIR}/.claude/skills" ] && [ ! -L "${WORKSPACE_DIR}/.claude/skills" ]; then
    rm -rf "${WORKSPACE_DIR}/.claude/skills"
  fi
  ln -sfn "../.agents/skills" "${WORKSPACE_DIR}/.claude/skills"
fi

# Allow git operations cleanly inside mounted workspaces (uses -e to support both repos and git worktrees)
if [ -e "${WORKSPACE_DIR}/.git" ]; then
  git config --global --add safe.directory "${WORKSPACE_DIR}" 2>/dev/null || true
  if [ -d "${WORKSPACE_DIR}/.githooks" ]; then
    git -C "${WORKSPACE_DIR}" config core.hooksPath .githooks
  fi
fi

# Persist bash history in the dedicated per-project history volume if available
if [ -d "${HOME}/.local/share/bash-history" ] && ! grep -q "HISTFILE=.*/bash-history" "${HOME}/.bashrc" 2>/dev/null; then
  cat >> "${HOME}/.bashrc" <<'EOF'

# Persistent container shell history
export HISTFILE="${HOME}/.local/share/bash-history/.bash_history"
export PROMPT_COMMAND='history -a'
EOF
fi

echo "==> [agent-container-init] Done."
