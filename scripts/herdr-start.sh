#!/usr/bin/env bash
# Launches a 3-pane Herdr workspace inside the devcontainer:
#   - Left pane (`worker`):         Worker agent
#   - Top-right pane (`reviewer`):  Reviewer agent (fresh context; ideally a different CLI/model)
#   - Bottom-right pane (`monitor`): Shell monitor (shows pane IDs and taskmd status)
#
# All three panes receive WORKER_PANE_ID, REVIEWER_PANE_ID, and MONITOR_PANE_ID
# in their environment so agents can coordinate without manual pane-ID copy/paste.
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

# Ensure the persistent Herdr server is running before issuing socket API calls
if ! herdr workspace list >/dev/null 2>&1; then
  echo "==> Starting headless Herdr server..."
  nohup herdr server >/tmp/herdr-server.log 2>&1 &
  for _ in $(seq 1 30); do
    if herdr workspace list >/dev/null 2>&1; then
      break
    fi
    sleep 0.2
  done
  if ! herdr workspace list >/dev/null 2>&1; then
    echo "ERROR: Herdr server failed to start. Check /tmp/herdr-server.log" >&2
    exit 1
  fi
fi

echo "==> Creating Herdr workspace '${PROJECT_NAME}' (Worker=${WORKER_AGENT}, Reviewer=${REVIEWER_AGENT})..."

CREATED_JSON="$(herdr workspace create --cwd "${REPO_ROOT}" --label "${PROJECT_NAME}" --no-focus)"
WORKER_PANE="$(printf '%s\n' "${CREATED_JSON}" | jq -r '.result.root_pane.pane_id')"

SPLIT_RIGHT_JSON="$(herdr pane split "${WORKER_PANE}" --direction right --cwd "${REPO_ROOT}" --no-focus)"
REVIEWER_PANE="$(printf '%s\n' "${SPLIT_RIGHT_JSON}" | jq -r '.result.pane.pane_id')"

SPLIT_DOWN_JSON="$(herdr pane split "${REVIEWER_PANE}" --direction down --cwd "${REPO_ROOT}" --no-focus)"
SHELL_PANE="$(printf '%s\n' "${SPLIT_DOWN_JSON}" | jq -r '.result.pane.pane_id')"

# Label panes for easy visual & programmatic discovery via `herdr pane list`
herdr pane rename "${WORKER_PANE}" "worker" >/dev/null
herdr pane rename "${REVIEWER_PANE}" "reviewer" >/dev/null
herdr pane rename "${SHELL_PANE}" "monitor" >/dev/null

PEER_ENV="export WORKER_PANE_ID='${WORKER_PANE}' REVIEWER_PANE_ID='${REVIEWER_PANE}' MONITOR_PANE_ID='${SHELL_PANE}'"

herdr pane run "${WORKER_PANE}" "${PEER_ENV} && echo '=== WORKER (${WORKER_AGENT}) | Pane ${WORKER_PANE} | Reviewer=${REVIEWER_PANE} ===' && ${WORKER_CMD}"
herdr pane run "${REVIEWER_PANE}" "${PEER_ENV} && echo '=== REVIEWER (${REVIEWER_AGENT}) | Pane ${REVIEWER_PANE} | Worker=${WORKER_PANE} ===' && ${REVIEWER_CMD}"
herdr pane run "${SHELL_PANE}" "${PEER_ENV} && echo '=== MONITOR | worker=${WORKER_PANE} reviewer=${REVIEWER_PANE} ===' && herdr pane list && taskmd list"

echo ""
echo "Herdr workspace '${PROJECT_NAME}' started:"
printf "  %-8s (%-6s): pane %s\n" "worker" "${WORKER_AGENT}" "${WORKER_PANE}"
printf "  %-8s (%-6s): pane %s\n" "reviewer" "${REVIEWER_AGENT}" "${REVIEWER_PANE}"
printf "  %-8s (%-6s): pane %s\n" "monitor" "shell" "${SHELL_PANE}"
echo ""
echo "Attach to the Herdr TUI by running:  herdr"
