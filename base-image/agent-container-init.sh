#!/usr/bin/env bash
# Idempotent runtime initializer for AgenticWork devcontainers.
# Why this runs at container creation (not only in Dockerfile):
#   ~/.gemini, ~/.claude, and ~/.codex are mounted as per-project Docker volumes
#   so CLI auth survives container rebuilds while staying isolated between projects.
#   Mounting volumes masks files written into those directories at image build time,
#   so this script wires global skill symlinks, default container-safe settings,
#   and Herdr integrations at container startup.
# (Git hooks are activated by includeIf rules in the image's /etc/gitconfig, not here; see ADR-0009.)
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

echo "==> [agent-container-init] Converging container-safe default agent configs..."
# These configs live in persistent per-project volumes, so they are converged on every run
# instead of seeded once: a newer image must be able to deliver new managed defaults to an
# existing project. Policy: managed deny rules are always merged in (union, user rules kept);
# managed scalar defaults are added only when the key is missing, so user choices win.

# 1. Antigravity CLI (agy): disable nested Linux sandbox inside Docker; allow autonomous runs
#    with best-effort deny rules mirroring .claude/settings.json. `command(...)` rules match by
#    literal token prefix, so these are soft defense-in-depth (the pre-push hook and GitHub
#    branch protection are the real guards).
AGY_SETTINGS="${HOME}/.gemini/antigravity-cli/settings.json"
AGY_MANAGED='{
  "agentMode": "auto",
  "enableTerminalSandbox": false,
  "toolPermission": "always-proceed",
  "permissions": {
    "deny": [
      "command(git push --force)",
      "command(git push -f)",
      "command(git push origin main)",
      "command(git push origin master)",
      "command(gh repo delete)",
      "command(gh pr merge)",
      "command(rm -rf /)"
    ]
  }
}'
# shellcheck disable=SC2016  # $m and $d are jq variables, not shell expansions
AGY_MERGE='($m | del(.permissions)) + .
  | .permissions = ((.permissions // {})
      | .deny = ((.deny // []) as $d
          | $d + [$m.permissions.deny[] | select(. as $r | $d | any(.[]; . == $r) | not)]))'
# `jq -e` fails on empty or whitespace-only input (jq alone exits 0 with no output there), so a
# truncated file takes the backup + reseed branch instead of being replaced by an empty file.
if [ -f "${AGY_SETTINGS}" ] \
  && jq -e --argjson m "${AGY_MANAGED}" "${AGY_MERGE}" "${AGY_SETTINGS}" > "${AGY_SETTINGS}.tmp" 2>/dev/null; then
  mv "${AGY_SETTINGS}.tmp" "${AGY_SETTINGS}"
else
  rm -f "${AGY_SETTINGS}.tmp"
  if [ -f "${AGY_SETTINGS}" ]; then
    backup="${AGY_SETTINGS}.invalid-$(date +%Y%m%d%H%M%S)"
    mv "${AGY_SETTINGS}" "${backup}"
    echo "    WARNING: ${AGY_SETTINGS} could not be merged (invalid JSON?); moved to ${backup} and reseeded." >&2
  fi
  jq . <<<"${AGY_MANAGED}" > "${AGY_SETTINGS}"
fi

# 2. OpenAI Codex CLI: disable nested sandbox inside Docker; avoid interactive stalls.
#    TOML has no jq equivalent here, so each managed key is prepended (top-level keys must precede
#    any [table]) only when the top-level section of config.toml does not already set it.
CODEX_CONFIG="${HOME}/.codex/config.toml"
CODEX_MANAGED='approval_policy = "never"
sandbox_mode = "danger-full-access"'
touch "${CODEX_CONFIG}"
codex_top="$(awk '/^[[:space:]]*\[/{exit} {print}' "${CODEX_CONFIG}")"
codex_missing=""
while IFS= read -r line; do
  key="${line%% =*}"
  grep -Eq "^[[:space:]]*${key}[[:space:]]*=" <<<"${codex_top}" || codex_missing+="${line}"$'\n'
done <<<"${CODEX_MANAGED}"
if [ -n "${codex_missing}" ]; then
  {
    echo "# Container-safe autonomous defaults managed by agent-container-init (the devcontainer itself is"
    echo "# the sandbox boundary). Edit a value to override it; deleted keys are re-added on the next start."
    printf '%s' "${codex_missing}"
    if [ -s "${CODEX_CONFIG}" ]; then echo; cat "${CODEX_CONFIG}"; fi
  } > "${CODEX_CONFIG}.tmp"
  mv "${CODEX_CONFIG}.tmp" "${CODEX_CONFIG}"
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
  known_safe_dirs="$(git config --global --get-all safe.directory || true)"
  if ! grep -Fxq -- "${WORKSPACE_DIR}" <<<"${known_safe_dirs}"; then
    git config --global --add safe.directory "${WORKSPACE_DIR}"
  fi
fi

# Persist bash history in the dedicated per-project history volume if available.
# PROMPT_COMMAND is chained (not overwritten) so shell integrations that hook it keep working, and the
# guard keeps nested shells from appending `history -a` twice.
# shellcheck disable=SC2016  # literal line written into .bashrc
PROMPT_LINE='case ";${PROMPT_COMMAND:-};" in *";history -a;"*|*"; history -a;"*) ;; *) export PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}" ;; esac'
if [ -f "${HOME}/.bashrc" ]; then
  # Migrate the overwriting line written by base image <= 0.2.0
  LEGACY_LINE="export PROMPT_COMMAND='history -a'"
  if grep -Fxq -- "${LEGACY_LINE}" "${HOME}/.bashrc"; then
    awk -v legacy="${LEGACY_LINE}" -v repl="${PROMPT_LINE}" '$0 == legacy {print repl; next} {print}' \
      "${HOME}/.bashrc" > "${HOME}/.bashrc.tmp"
    mv "${HOME}/.bashrc.tmp" "${HOME}/.bashrc"
  fi
fi
if [ -d "${HOME}/.local/share/bash-history" ] && ! grep -q "HISTFILE=.*/bash-history" "${HOME}/.bashrc" 2>/dev/null; then
  {
    echo ""
    echo "# Persistent container shell history"
    # shellcheck disable=SC2016  # literal line written into .bashrc
    echo 'export HISTFILE="${HOME}/.local/share/bash-history/.bash_history"'
    echo "${PROMPT_LINE}"
  } >> "${HOME}/.bashrc"
fi

echo "==> [agent-container-init] Done."
