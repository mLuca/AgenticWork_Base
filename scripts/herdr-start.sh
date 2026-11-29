#!/usr/bin/env bash
# Launches a 3-pane Herdr workspace inside the devcontainer:
#   - Left pane:         Worker agent
#   - Top-right pane:    Reviewer agent (fresh context; ideally a different CLI/model)
#   - Bottom-right pane: Shell monitor (shows pane IDs and taskmd status)
#
# Usage:
#   WORKER_AGENT=claude REVIEWER_AGENT=codex bash ./scripts/herdr-start.sh
#   WORKER_AGENT=agy    REVIEWER_AGENT=claude bash ./scripts/herdr-start.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_NAME="$(basename "${REPO_ROOT}")"
WORKER_AGENT="${WORKER_AGENT:-claude}"
REVIEWER_AGENT="${REVIEWER_AGENT:-codex}"

if ! command -v herdr >/dev/null 2>&1; then
  echo "ERROR: 'herdr' is not installed in PATH. Run this inside the devcontainer." >&2
  exit 1
fi

agent_cmd() {
  case "$1" in
    agy)    echo "agy" ;;
    claude) echo "claude --dangerously-skip-permissions" ;;
    codex)  echo "codex" ;;
    shell)  echo "bash" ;;
    *)
      echo "ERROR: Unknown agent '$1'. Supported values: agy | claude | codex | shell" >&2
      exit 1
      ;;
  esac
}

WORKER_CMD="$(agent_cmd "${WORKER_AGENT}")"
REVIEWER_CMD="$(agent_cmd "${REVIEWER_AGENT}")"

echo "==> Creating Herdr workspace '${PROJECT_NAME}' (Worker=${WORKER_AGENT}, Reviewer=${REVIEWER_AGENT})..."

CREATED_JSON="$(herdr workspace create --cwd "${REPO_ROOT}" --label "${PROJECT_NAME}" --no-focus)"
WORKER_PANE="$(printf '%s\n' "${CREATED_JSON}" | jq -r '.result.root_pane.pane_id')"

SPLIT_RIGHT_JSON="$(herdr pane split "${WORKER_PANE}" --direction right --no-focus)"
REVIEWER_PANE="$(printf '%s\n' "${SPLIT_RIGHT_JSON}" | jq -r '.result.pane.pane_id')"

SPLIT_DOWN_JSON="$(herdr pane split "${REVIEWER_PANE}" --direction down --no-focus)"
SHELL_PANE="$(printf '%s\n' "${SPLIT_DOWN_JSON}" | jq -r '.result.pane.pane_id')"

herdr pane run "${WORKER_PANE}" "echo '=== WORKER (${WORKER_AGENT}) | Pane ${WORKER_PANE} ===' && ${WORKER_CMD}"
herdr pane run "${REVIEWER_PANE}" "echo '=== REVIEWER (${REVIEWER_AGENT}) | Pane ${REVIEWER_PANE} ===' && ${REVIEWER_CMD}"
herdr pane run "${SHELL_PANE}" "echo '=== MONITOR | Worker=${WORKER_PANE} Reviewer=${REVIEWER_PANE} ===' && herdr pane list && taskmd list"

echo ""
echo "Herdr workspace '${PROJECT_NAME}' started:"
echo "  Worker   (${WORKER_AGENT}):   pane ${WORKER_PANE}"
echo "  Reviewer (${REVIEWER_AGENT}): pane ${REVIEWER_PANE}"
echo "  Shell / Monitor:              pane ${SHELL_PANE}"
echo ""
echo "Attach to the Herdr TUI by running:  herdr"
