#!/usr/bin/env bash
# Launches a 3-pane Herdr workspace inside the AgenticWork devcontainer:
#   - Left pane (`worker`):          Worker agent (runs in REPO_ROOT; owns task state)
#   - Top-right pane (`reviewer`):   Reviewer agent (runs in a container-local clone that only
#                                    sees committed state; reads/writes task state in REPO_ROOT
#                                    via `taskmd -d`)
#   - Bottom-right pane (`monitor`): Shell monitor (shows pane IDs and taskmd status)
#
# The Reviewer clone is created (or `git fetch`ed) only when this script starts; it is not kept
# in sync afterwards. `review-task` fetches and checks out the handed-off commit SHA on every
# review round, so the Reviewer always reviews exactly what the Worker committed.
#
# Idempotency: refuses to start if a Herdr workspace labeled with the project name already
# exists, so a second run never spawns a duplicate set of agents on the same tree.
#
# All three panes receive WORKER_PANE_ID, REVIEWER_PANE_ID, MONITOR_PANE_ID, WORKER_REPO_ROOT,
# and REVIEW_CLONE in their environment so agents can coordinate without manual copy/paste.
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

# Prepare a container-local clone for the Reviewer. Unlike a git worktree, it writes nothing
# into the bind-mounted .git (no container-absolute paths leaking to host Git), lives outside
# the repo (no nested copy for test/lint tools to scan), and only ever sees committed state.
# `--no-local` copies objects through the regular Git transport instead of hardlinking/copying
# the bind-mounted object store directly, which fails with "dubious ownership" on Docker
# Desktop bind mounts.
REVIEW_CLONE="${REVIEW_CLONE:-/tmp/herdr-review/${PROJECT_NAME}}"
REVIEWER_CWD="${REPO_ROOT}"
if [ -e "${REPO_ROOT}/.git" ] && git -C "${REPO_ROOT}" rev-parse --verify HEAD >/dev/null 2>&1; then
  if [ -d "${REVIEW_CLONE}/.git" ]; then
    git -C "${REVIEW_CLONE}" fetch --prune -q origin
  else
    echo "==> Creating container-local Reviewer clone at ${REVIEW_CLONE}..."
    mkdir -p "$(dirname "${REVIEW_CLONE}")"
    git clone -q --no-local "${REPO_ROOT}" "${REVIEW_CLONE}"
  fi
  # .claude/skills is gitignored, so a fresh clone needs its own link
  if [ -d "${REVIEW_CLONE}/.agents/skills" ]; then
    mkdir -p "${REVIEW_CLONE}/.claude"
    ln -sfn "../.agents/skills" "${REVIEW_CLONE}/.claude/skills"
  fi
  REVIEWER_CWD="${REVIEW_CLONE}"
else
  echo "WARNING: ${REPO_ROOT} has no commits yet; the Reviewer will share the Worker's working tree." >&2
  echo "         Commit once and re-run to get an isolated Reviewer clone." >&2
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

# Refuse to spawn a duplicate set of agents if this project's workspace already exists.
# Fail closed: an unreadable workspace list must not be mistaken for "no such workspace".
WORKSPACES_JSON="$(herdr workspace list)"
if ! EXISTING_WS="$(printf '%s\n' "${WORKSPACES_JSON}" | jq -er --arg label "${PROJECT_NAME}" \
  '[.result.workspaces[] | select(.label == $label) | .workspace_id] | join(" ")')"; then
  echo "ERROR: Could not parse 'herdr workspace list' output; refusing to continue." >&2
  exit 1
fi
if [ -n "${EXISTING_WS}" ]; then
  echo "ERROR: A Herdr workspace labeled '${PROJECT_NAME}' already exists (${EXISTING_WS})." >&2
  echo "       Attach to it by running 'herdr', or close it first with" >&2
  echo "       'herdr workspace close <id>' (or 'just herdr-stop' to stop the server)." >&2
  exit 1
fi

echo "==> Creating Herdr workspace '${PROJECT_NAME}' (Worker=${WORKER_AGENT}, Reviewer=${REVIEWER_AGENT})..."

CREATED_JSON="$(herdr workspace create --cwd "${REPO_ROOT}" --label "${PROJECT_NAME}" --no-focus)"
WORKER_PANE="$(printf '%s\n' "${CREATED_JSON}" | jq -er '.result.root_pane.pane_id')"

SPLIT_RIGHT_JSON="$(herdr pane split "${WORKER_PANE}" --direction right --cwd "${REVIEWER_CWD}" --no-focus)"
REVIEWER_PANE="$(printf '%s\n' "${SPLIT_RIGHT_JSON}" | jq -er '.result.pane.pane_id')"

SPLIT_DOWN_JSON="$(herdr pane split "${REVIEWER_PANE}" --direction down --cwd "${REPO_ROOT}" --no-focus)"
SHELL_PANE="$(printf '%s\n' "${SPLIT_DOWN_JSON}" | jq -er '.result.pane.pane_id')"

# Label panes for easy visual & programmatic discovery via `herdr pane list`
herdr pane rename "${WORKER_PANE}" "worker" >/dev/null
herdr pane rename "${REVIEWER_PANE}" "reviewer" >/dev/null
herdr pane rename "${SHELL_PANE}" "monitor" >/dev/null

PEER_ENV="export WORKER_PANE_ID='${WORKER_PANE}' REVIEWER_PANE_ID='${REVIEWER_PANE}' MONITOR_PANE_ID='${SHELL_PANE}' WORKER_REPO_ROOT='${REPO_ROOT}' REVIEW_CLONE='${REVIEWER_CWD}'"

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
