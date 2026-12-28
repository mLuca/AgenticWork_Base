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
#   bash ./scripts/herdr-start.sh [<worker> [<reviewer>]]
#   WORKER_AGENT=agy REVIEWER_AGENT=claude bash ./scripts/herdr-start.sh
#
# Each pane's CLI is the first non-empty one of: the argument, WORKER_AGENT/REVIEWER_AGENT, and
# agents.worker/agents.reviewer of .agenticwork.json on main or its built-in default (ADR-0014).
set -euo pipefail

if [ "${AGENTIC_WORK_CONTAINER:-}" != "1" ]; then
  echo "ERROR: Refusing to run herdr-start.sh outside an AgenticWork DevContainer." >&2
  echo "       AGENTIC_WORK_CONTAINER=1 is required because this script launches agents" >&2
  echo "       with autonomous/unprompted flags (e.g. --dangerously-skip-permissions)." >&2
  exit 1
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_NAME="$(basename "${REPO_ROOT}")"

# agent_for <key> <argument> <environment value>: the CLI for a pane. The config is read only if it's needed.
agent_for() {
  if [ -n "$2$3" ]; then
    printf '%s\n' "${2:-$3}"
  else
    (cd "${REPO_ROOT}" && bash scripts/agent-config.sh get "$1")
  fi
}

WORKER_AGENT="$(agent_for agents.worker "${1:-}" "${WORKER_AGENT:-}")"
REVIEWER_AGENT="$(agent_for agents.reviewer "${2:-}" "${REVIEWER_AGENT:-}")"

if ! command -v herdr >/dev/null 2>&1; then
  echo "ERROR: 'herdr' is not installed in PATH. Run this inside the devcontainer." >&2
  exit 1
fi

# The CLIs this script can launch. scripts/agent-config.sh accepts the same names for agents.worker and
# agents.reviewer; tests/herdr-start.bats fails when the two lists differ.
declare -A AGENT_CMDS=(
  [agy]="agy"
  [claude]="claude --dangerously-skip-permissions"
  [codex]="codex"
  [shell]="bash"
)

agent_cmd() {
  local supported
  if [ -z "${AGENT_CMDS[$1]:-}" ]; then
    supported="$(printf '%s\n' "${!AGENT_CMDS[@]}" | sort | paste -sd '|' | sed 's/|/ | /g')"
    echo "ERROR: Unknown agent '$1'. Supported values: ${supported}" >&2
    exit 1
  fi
  echo "${AGENT_CMDS[$1]}"
}

WORKER_CMD="$(agent_cmd "${WORKER_AGENT}")"
REVIEWER_CMD="$(agent_cmd "${REVIEWER_AGENT}")"

# --- Host credential forwarding guard (ADR-0010) -------------------------------------------
# VS Code Dev Containers configures a git credential helper that forwards requests over IPC to
# the host's (usually account-wide) GitHub sign-in. The handles it needs are inherited from the
# terminal this script runs in, so strip them from the Herdr server and from every pane.
# VSCODE_IPC_HOOK_CLI (the `code` CLI's socket) is stripped too: it lets a process open files and
# windows in the host VS Code, open any non-file URL on the host (browser, protocol handlers), and
# manage extensions (ADR-0010 Decision 1, tpl-009).
# This is a SOFT guard: it stops a benign agent from accidentally authenticating as the human or
# driving the host window, not a prompt-injected one (same UID as VS Code; the sockets are
# discoverable in /tmp). The hard boundary is the host-side VS Code settings in ADR-0010, or not
# attaching VS Code during autonomous runs.
FORWARDING_VARS=(REMOTE_CONTAINERS_IPC VSCODE_GIT_IPC_HANDLE VSCODE_IPC_HOOK_CLI GIT_ASKPASS SSH_ASKPASS SSH_AUTH_SOCK)
FORWARDING_VARS_REGEX='^(REMOTE_CONTAINERS_IPC|VSCODE_GIT_IPC_HANDLE|VSCODE_IPC_HOOK_CLI|GIT_ASKPASS|SSH_ASKPASS|SSH_AUTH_SOCK|VSCODE_GIT_ASKPASS_[A-Za-z0-9_]*)$'

# `env` arguments that remove every forwarding variable present in this script's environment.
SANITIZE_ENV_ARGS=()
for var in "${FORWARDING_VARS[@]}" $(compgen -e | grep -E '^VSCODE_GIT_ASKPASS_' || true); do
  SANITIZE_ENV_ARGS+=(-u "${var}")
done

# Shell prefix for `herdr pane run`: evaluated inside the pane, so it also removes any
# VSCODE_GIT_ASKPASS_* name the pane may have inherited that this script does not know about.
PANE_SANITIZE="unset ${FORWARDING_VARS[*]}; unset \$(env | sed -n 's/^\\(VSCODE_GIT_ASKPASS_[A-Za-z0-9_]*\\)=.*/\\1/p')"

# Self-test: with forwarding stripped and any legitimately configured Tier 1/2 token removed
# (GH_TOKEN/GITHUB_TOKEN unset, empty GH_CONFIG_DIR), git must not obtain a GitHub password.
# Inside the pipeline every `password=` line is replaced by a bare marker, so only a count and
# git's exit status leave it: credential material is never printed, logged, or written to a
# file. Fails closed, including when the credential helper hangs and `timeout` kills it.
credential_forwarding_selftest() {
  local empty_gh_config result count rc
  empty_gh_config="$(mktemp -d)"
  result="$({ printf 'protocol=https\nhost=github.com\n\n' \
      | timeout 20 env "${SANITIZE_ENV_ARGS[@]}" -u GH_TOKEN -u GITHUB_TOKEN \
          GH_CONFIG_DIR="${empty_gh_config}" GIT_TERMINAL_PROMPT=0 \
          git credential fill 2>/dev/null
      echo "__selftest_rc=$?"; } \
    | sed -n -e 's/^password=.*/__selftest_password/p' -e 's/^__selftest_rc=\([0-9]*\)$/rc=\1/p')"
  rm -rf "${empty_gh_config}"
  count="$(printf '%s\n' "${result}" | grep -c '^__selftest_password$' || true)"
  rc="$(printf '%s\n' "${result}" | sed -n 's/^rc=//p')"
  if [ "${rc}" = "124" ] || [ "${rc}" = "137" ] || [ -z "${rc}" ]; then
    echo "ERROR: Self-test inconclusive: 'git credential fill' timed out or did not report a status." >&2
    echo "       A credential helper may be waiting on host IPC. Refusing to start (fail closed);" >&2
    echo "       see docs/adr/0010-vscode-credential-forwarding.md." >&2
    exit 1
  fi
  if [ "${count}" != "0" ]; then
    echo "ERROR: Self-test failed: git can still obtain a GitHub credential without GH_TOKEN." >&2
    echo "       Host credential forwarding (or an ambient credential store) is reachable from" >&2
    echo "       agent panes. Disable it as described in docs/adr/0010-vscode-credential-forwarding.md." >&2
    exit 1
  fi
  echo "==> Self-test: credential forwarding blocked."
}

# Names (never values) of forwarding variables in a running process's environment.
forwarding_vars_in_process() {
  { tr '\0' '\n' < "/proc/$1/environ" | cut -d= -f1 | grep -E "${FORWARDING_VARS_REGEX}" || true; } | sort -u
}

credential_forwarding_selftest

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
# An already-running server keeps leaking whatever environment it was started with into every
# new pane, so refuse to reuse one that still carries forwarding variables (ADR-0010).
if herdr workspace list >/dev/null 2>&1; then
  SERVER_PIDS="$(pgrep -f '^([^ ]*/)?herdr server$' || true)"
  if [ -z "${SERVER_PIDS}" ]; then
    echo "ERROR: A Herdr server is reachable but its process could not be found to check its" >&2
    echo "       environment for VS Code IPC or credential-forwarding variables. Run 'just herdr-stop' first." >&2
    exit 1
  fi
  for pid in ${SERVER_PIDS}; do
    if [ ! -r "/proc/${pid}/environ" ]; then
      echo "ERROR: Cannot read the environment of Herdr server PID ${pid}. Run 'just herdr-stop' first." >&2
      exit 1
    fi
    LEAKED="$(forwarding_vars_in_process "${pid}" | tr '\n' ' ' || true)"
    if [ -n "${LEAKED}" ]; then
      echo "ERROR: The running Herdr server (PID ${pid}) carries VS Code IPC or credential-forwarding variables:" >&2
      echo "       ${LEAKED}" >&2
      echo "       New panes would inherit them. Run 'just herdr-stop' first, then re-run this recipe." >&2
      exit 1
    fi
  done
else
  echo "==> Starting headless Herdr server (VS Code IPC and credential-forwarding variables removed)..."
  nohup env "${SANITIZE_ENV_ARGS[@]}" herdr server >/dev/null 2>&1 &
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

PEER_ENV="${PANE_SANITIZE}; export WORKER_PANE_ID='${WORKER_PANE}' REVIEWER_PANE_ID='${REVIEWER_PANE}' MONITOR_PANE_ID='${SHELL_PANE}' WORKER_REPO_ROOT='${REPO_ROOT}' REVIEW_CLONE='${REVIEWER_CWD}'"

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
