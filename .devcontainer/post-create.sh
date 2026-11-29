#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# 1. Wire global Superpowers skills, default CLI settings, Herdr integrations, and .claude/skills link
if command -v agent-container-init >/dev/null 2>&1; then
  agent-container-init "${REPO_ROOT}"
else
  echo "WARNING: agent-container-init not found in PATH." >&2
fi

# 2. Validate taskmd task files if present
if command -v taskmd >/dev/null 2>&1 && [ -d "${REPO_ROOT}/tasks" ]; then
  echo "==> Validating taskmd tasks..."
  taskmd validate "${REPO_ROOT}/tasks" || true
fi

# 3. Print quick environment readiness summary
echo ""
echo "============================================================"
echo " AgenticWork DevContainer Ready"
echo "============================================================"
for bin in git gh just herdr taskmd agy claude codex; do
  if command -v "${bin}" >/dev/null 2>&1; then
    printf "  [ok] %-8s -> %s\n" "${bin}" "$(command -v "${bin}")"
  else
    printf "  [--] %-8s (not installed)\n" "${bin}"
  fi
done
echo ""
echo "Quick start:"
echo "  1. Authenticate any CLI once (persisted in Docker volumes): agy | claude | codex"
echo "  2. Launch Worker + Reviewer panes in Herdr:                 just herdr-start"
echo "  3. Inspect tasks / parallel tracks:                         just tasks | just tracks"
echo "  4. Run deterministic verification gate:                     just check"
echo "============================================================"
