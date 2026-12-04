#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 1. Wire global Superpowers skills, default CLI settings, Herdr integrations,
#    and the workspace .claude/skills link. (Git hooks come from includeIf rules in the image's /etc/gitconfig; see ADR-0009.)
if command -v agent-container-init >/dev/null 2>&1; then
  agent-container-init "${REPO_ROOT}"
else
  echo "ERROR: agent-container-init not found in PATH." >&2
  exit 1
fi

# 2. Validate taskmd task files strictly (fail loudly on broken frontmatter)
if [ -d "${REPO_ROOT}/tasks" ]; then
  if ! command -v taskmd >/dev/null 2>&1; then
    echo "ERROR: taskmd not found in PATH." >&2
    exit 1
  fi
  echo "==> Validating taskmd tasks..."
  taskmd validate "${REPO_ROOT}/tasks"
fi

# 3. Persistent per-project git identity on the ~/.config/git volume (ADR-0011): identity only,
#    seeded once from a VS Code-copied ~/.gitconfig; warns (never fails) when it is missing.
bash "${REPO_ROOT}/.devcontainer/git-identity.sh"

# 4. Print quick environment readiness summary
echo ""
echo "============================================================"
echo " AgenticWork DevContainer Ready"
echo "============================================================"
for bin in git gh just shellcheck hadolint bats herdr taskmd agy claude codex; do
  if command -v "${bin}" >/dev/null 2>&1; then
    printf "  [ok] %-10s -> %s\n" "${bin}" "$(command -v "${bin}")"
  else
    printf "  [--] %-10s (not installed)\n" "${bin}"
  fi
done
echo ""
echo "Quick start:"
echo "  1. Authenticate any CLI once for this project: agy | claude | codex"
echo "     (and set a git identity if warned above:   git config --file ~/.config/git/config user.name|user.email ...)"
echo "  2. Launch Worker + Reviewer panes in Herdr:    just herdr-start"
echo "  3. Inspect tasks / parallel tracks:            just tasks | just tracks"
echo "  4. Run deterministic verification gate:        just check"
echo "============================================================"
