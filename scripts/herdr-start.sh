#!/usr/bin/env bash
# Launches a 3-pane Herdr workspace inside the AgenticWork devcontainer:
#   - Left pane (`worker`):          Worker agent (runs in REPO_ROOT)
#   - Top-right pane (`reviewer`):   Reviewer agent (runs in isolated .worktrees/reviewer)
#   - Bottom-right pane (`monitor`): Shell monitor (shows pane IDs and taskmd status)
#
# All three panes receive WORKER_PANE_ID, REVIEWER_PANE_ID, and MONITOR_PANE_ID
# in their environment so agents can coordinate without manual pane-ID copy/paste.
#
# Safety: refuses to run outside an AgenticWork container (AGENTIC_WORK_CONTAINER=1)
# so autonomous flags like `--dangerously-skip-permissions` never execute on a host.
#
# Usage:
#   WORKER_AGENT=claude REVIEWER_AGENT=codex bash ./scripts/herdr-start.sh
#   WORKER_AGENT=agy    REVIEWER_AGENT=claude bash ./scripts/herdr-start.sh
set -euo pipefail

if [ "${AGENTIC_WORK_CONTAINER:-}" != "1" ]; then
  echo "ERROR: Refusing to run herdr-start.sh outside an AgenticWork DevContainer." >&2
  echo "       AGENTIC_WORK_CONTAINER=1 is required because this script launches agents" >&2
  echo "       with autonomous/unprompted flags (e.g. --dangerously-skip-permissions)." >&2
  exit 1
fi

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

# Prepare an isolated detached git worktree for the Reviewer so Reviewer checkouts
# and `just check` runs never collide with Worker edits in REPO_ROOT.
REVIEWER_CWD="${REPO_ROOT}"
if [ -e "${REPO_ROOT}/.git" ] && git -C "${REPO_ROOT}" rev-parse --verify HEAD >/dev/null 2>&1; then
  REVIEWER_WT="${REPO_ROOT}/.worktrees/reviewer"
  if [ ! -e "${REVIEWER_WT}/.git" ]; then
    mkdir -p "${REPO_ROOT}/.worktrees"
    echo "==> Creating isolated Reviewer worktree at ${REVIEWER_WT}..."
    git -C "${REPO_ROOT}" worktree add --detach "${REVIEWER_WT}" HEAD >/dev/null
  fi
  # Ensure Reviewer worktree also has the workspace .claude/skills link
  if [ -d "${REVIEWER_WT}/.agents/skills" ]; then
    mkdir -p "${REVIEWER_WT}/.claude"
    ln -sfn "../.agents/skills" "${REVIEWER_WT}/.claude/skills"
  fi
  git config --global --add safe.directory "${REVIEWER_WT}" 2>/dev/null || true
  REVIEWER_CWD="${REVIEWER_WT}"
fi

# Ensure the persistent Herdr server is running before issuing socket API calls.
# Herdr writes its own server logs to ~/.config/herdr/herdr-server.log.
if ! herdr workspace list >/dev/null 2>&1; then
  echo "==> Starting headless Herdr server..."
  nohup herdr server >/dev/null 2>&1 &
  for _ in $(seq 1 30); do
    if herdr workspace list >/dev/null 2>&1; then
      break
    fi
    sleep 0.2
  done
  if ! herdr workspace list >/dev/null 2>&1; then
    echo "ERROR: Herdr server failed to start. Check ~/.config/herdr/herdr-server.log" >&2
    exit 1
  fi
fi

echo "==> Creating Herdr workspace '${PROJECT_NAME}' (Worker=${WORKER_AGENT}, Reviewer=${REVIEWER_AGENT})..."

CREATED_JSON="$(herdr workspace create --cwd "${REPO_ROOT}" --label "${PROJECT_NAME}" --no-focus)"
WORKER_PANE="$(printf '%s\n' "${CREATED_JSON}" | jq -r '.result.root_pane.pane_id')"

SPLIT_RIGHT_JSON="$(herdr pane split "${WORKER_PANE}" --direction right --cwd "${REVIEWER_CWD}" --no-focus)"
REVIEWER_PANE="$(printf '%s\n' "${SPLIT_RIGHT_JSON}" | jq -r '.result.pane.pane_id')"

SPLIT_DOWN_JSON="$(herdr pane split "${REVIEWER_PANE}" --direction down --cwd "${REPO_ROOT}" --no-focus)"
SHELL_PANE="$(printf '%s\n' "${SPLIT_DOWN_JSON}" | jq -r '.result.pane.pane_id')"

# Label panes for easy visual & programmatic discovery via `herdr pane list`
herdr pane rename "${WORKER_PANE}" "worker" >/dev/null
herdr pane rename "${REVIEWER_PANE}" "reviewer" >/dev/null
herdr pane rename "${SHELL_PANE}" "monitor" >/dev/null

PEER_ENV="export WORKER_PANE_ID='${WORKER_PANE}' REVIEWER_PANE_ID='${REVIEWER_PANE}' MONITOR_PANE_ID='${SHELL_PANE}'"

herdr pane run "${WORKER_PANE}" "${PEER_ENV} && echo '=== WORKER (${WORKER_AGENT}) | Pane ${WORKER_PANE} | Reviewer=${REVIEWER_PANE} ===' && ${WORKER_CMD}"
herdr pane run "${REVIEWER_PANE}" "${PEER_ENV} && echo '=== REVIEWER (${REVIEWER_AGENT}) | Pane ${REVIEWER_PANE} | Worker=${WORKER_PANE} | CWD=${REVIEWER_CWD} ===' && ${REVIEWER_CMD}"
herdr pane run "${SHELL_PANE}" "${PEER_ENV} && echo '=== MONITOR | worker=${WORKER_PANE} reviewer=${REVIEWER_PANE} ===' && herdr pane list && taskmd list"

echo ""
echo "Herdr workspace '${PROJECT_NAME}' started:"
printf "  %-8s (%-6s): pane %s  [%s]\n" "worker" "${WORKER_AGENT}" "${WORKER_PANE}" "${REPO_ROOT}"
printf "  %-8s (%-6s): pane %s  [%s]\n" "reviewer" "${REVIEWER_AGENT}" "${REVIEWER_PANE}" "${REVIEWER_CWD}"
printf "  %-8s (%-6s): pane %s  [%s]\n" "monitor" "shell" "${SHELL_PANE}" "${REPO_ROOT}"
echo ""
echo "Attach to the Herdr TUI by running:  herdr"
echo "Stop the Herdr server anytime via:   just herdr-stop"
