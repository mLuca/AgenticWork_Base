#!/usr/bin/env bash
# Launches a 3-pane Herdr workspace inside the AgenticWork devcontainer:
#   - Left pane (`worker`):          Worker agent (runs in REPO_ROOT; owns task state)
#   - Top-right pane (`reviewer`):   Reviewer agent (runs in a container-local clone that only
#                                    sees committed state; reads/writes task state in REPO_ROOT
#                                    via `taskmd -d`)
#   - Bottom-right pane (`monitor`): Shell monitor (shows pane IDs and taskmd status)
#
# The Reviewer clone is created (or `git fetch`ed) only when this script creates the workspace; it is
# not kept in sync afterwards. `review-task` fetches and checks out the handed-off commit SHA on every
# review round, so the Reviewer always reviews exactly what the Worker committed.
#
# Idempotency: refuses to start if a Herdr workspace labeled with the project name already
# exists, so a second run never spawns a duplicate set of agents on the same tree. Only if this script
# had to start the server itself, such a workspace is one that Herdr restored, with resumed agents that lack
# everything below: it is closed and replaced.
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
#   bash ./scripts/herdr-start.sh --add-worker [<worker>]
#
# --add-worker (`just herdr-add-worker`) adds a pane `worker-<n>` to the workspace that is already
# running. It has the same guards, but starts no server and never touches the Reviewer's clone, where a
# review may be under way. The panes are found by label, so it works from any terminal in the container.
# It refuses a restored workspace, whose Reviewer was resumed by Herdr and not started by this script.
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

ADD_WORKER=0
if [ "${1:-}" = --add-worker ]; then
  ADD_WORKER=1
  shift
  if [ "$#" -gt 1 ]; then
    echo "ERROR: Usage: herdr-start.sh --add-worker [<worker>]" >&2
    exit 1
  fi
fi

# The project is the main checkout, also when this script is called from a task worktree. Outside a git
# checkout it is the script's folder.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GIT_COMMON="$(git -C "${REPO_ROOT}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
if [ "${GIT_COMMON##*/}" = .git ]; then
  REPO_ROOT="${GIT_COMMON%/.git}"
fi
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
if [ "${ADD_WORKER}" -eq 0 ]; then
  REVIEWER_AGENT="$(agent_for agents.reviewer "${2:-}" "${REVIEWER_AGENT:-}")"
fi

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
if [ "${ADD_WORKER}" -eq 0 ]; then
  REVIEWER_CMD="$(agent_cmd "${REVIEWER_AGENT}")"
fi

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

# Whether herdr-start started what runs in <pane>: at least one of its foreground processes has
# WORKER_PANE_ID (the name is enough, no value is read out). False if that can't be determined.
started_by_herdr_start() {
  local pids pid
  pids="$(herdr pane process-info --pane "$1" 2>/dev/null \
    | jq -r '.result.process_info.foreground_processes[].pid' 2>/dev/null)" || return 1
  for pid in ${pids}; do
    if { tr '\0' '\n' < "/proc/${pid}/environ" | cut -d= -f1 | grep -x WORKER_PANE_ID; } >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

credential_forwarding_selftest

# Ensure the persistent Herdr server is running before issuing socket API calls.
# Herdr writes its own server logs to ~/.config/herdr/herdr-server.log.
# An already-running server keeps leaking whatever environment it was started with into every
# new pane, so refuse to reuse one that still carries forwarding variables (ADR-0010).
SERVER_STARTED=0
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
elif [ "${ADD_WORKER}" -eq 1 ]; then
  echo "ERROR: No Herdr server is running, so there is no workspace to add a Worker to." >&2
  echo "       Run 'just herdr-start' first." >&2
  exit 1
else
  echo "==> Starting headless Herdr server (VS Code IPC and credential-forwarding variables removed)..."
  # Without the peer variables too, if this runs in a pane: agents that Herdr resumes get the server's
  # environment, and started_by_herdr_start would take them for prepared ones.
  nohup env "${SANITIZE_ENV_ARGS[@]}" -u WORKER_PANE_ID -u REVIEWER_PANE_ID -u MONITOR_PANE_ID \
    -u WORKER_REPO_ROOT -u REVIEW_CLONE herdr server >/dev/null 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 30); do
    sleep 0.2   # first, so that a server that finds another one running has exited
    if herdr workspace list >/dev/null 2>&1; then
      break
    fi
  done
  if ! herdr workspace list >/dev/null 2>&1; then
    echo "ERROR: Herdr server failed to start. Check ~/.config/herdr/herdr-server.log" >&2
    exit 1
  fi
  # The server that answers must be this one: only then are its workspaces restored ones.
  if ! kill -0 "${SERVER_PID}" 2>/dev/null && ! wait "${SERVER_PID}"; then
    echo "ERROR: Another Herdr server was started at the same time. Run this recipe again." >&2
    exit 1
  fi
  SERVER_STARTED=1
fi

# Look up this project's workspace.
# Fail closed: an unreadable workspace list, or a workspace without its ID, must not be mistaken for "no such workspace".
WORKSPACES_JSON="$(herdr workspace list)"
if ! EXISTING_WS="$(printf '%s\n' "${WORKSPACES_JSON}" | jq -er --arg label "${PROJECT_NAME}" \
  '[.result.workspaces[] | select(.label == $label) | (.workspace_id // error("missing workspace_id"))] | join(" ")')"; then
  echo "ERROR: Could not parse 'herdr workspace list' output; refusing to continue." >&2
  exit 1
fi

# Shell prefix for a pane whose Worker is <pane>: strips the forwarding variables, then exports the
# peers. Needs REVIEWER_PANE, SHELL_PANE and REVIEWER_CWD.
peer_env() {
  printf '%s' "${PANE_SANITIZE}; export WORKER_PANE_ID='$1' REVIEWER_PANE_ID='${REVIEWER_PANE}' MONITOR_PANE_ID='${SHELL_PANE}' WORKER_REPO_ROOT='${REPO_ROOT}' REVIEW_CLONE='${REVIEWER_CWD}'"
}

# --- Another Worker in the running workspace (--add-worker) ----------------------------------

# Set PANES to the panes of workspace <id>, as a JSON array.
load_panes() {
  local json
  if ! json="$(herdr pane list)" \
    || ! PANES="$(jq -ce --arg ws "$1" '[.result.panes[] | select(.workspace_id == $ws)]' <<<"${json}" 2>/dev/null)"; then
    echo "ERROR: Could not read the panes from 'herdr pane list'; no Worker was added." >&2
    exit 1
  fi
}

# Print <field> of the one pane labeled <label>.
pane_field() {
  local value
  if ! value="$(jq -er --arg label "$1" --arg field "$2" \
    '[.[] | select(.label == $label)] | if length == 1 then .[0][$field] else null end' <<<"${PANES}")"; then
    echo "ERROR: The workspace '${PROJECT_NAME}' needs exactly one pane labeled '$1' with a $2 (see 'herdr pane list')." >&2
    echo "       Rename the panes, or close the workspace and run 'just herdr-start'." >&2
    exit 1
  fi
  printf '%s\n' "${value}"
}

close_new_pane() {
  if herdr pane close "${NEW_PANE}" >/dev/null; then
    echo "ERROR: The new Worker could not be started; its pane ${NEW_PANE} was closed again." >&2
  else
    echo "ERROR: The new Worker could not be started. Close its pane: herdr pane close ${NEW_PANE}" >&2
  fi
}

# How to get from a workspace <id> without prepared agents to a fresh one. herdr-stop comes first: it also
# gets rid of a server that carries forwarding variables, which herdr-start would refuse.
restart_advice() {
  echo "       run 'just herdr-stop' and then 'just herdr-start' in a terminal outside Herdr. If other projects" >&2
  echo "       use this server too, run 'herdr workspace close $1' instead of 'just herdr-stop'." >&2
}

add_worker() {
  local ws="$1" worker worker_cwd number label json
  case "${ws}" in
    "")
      echo "ERROR: There is no Herdr workspace labeled '${PROJECT_NAME}'. Run 'just herdr-start' first." >&2
      exit 1 ;;
    *" "*)
      echo "ERROR: Several Herdr workspaces are labeled '${PROJECT_NAME}' (${ws}). Close all but one" >&2
      echo "       with 'herdr workspace close <id>'." >&2
      exit 1 ;;
  esac

  load_panes "${ws}"
  worker="$(pane_field worker pane_id)"
  worker_cwd="$(pane_field worker cwd)"
  REVIEWER_PANE="$(pane_field reviewer pane_id)"
  # Where the Reviewer really works: herdr-start may have used another path than the default.
  REVIEWER_CWD="$(pane_field reviewer cwd)"
  # The clone's folder is named like the project, so its own copy of this script finds this workspace.
  # (Without commits, herdr-start puts both agents into the project folder.)
  if [ "${REPO_ROOT}" = "${REVIEWER_CWD}" ] && [ "${REPO_ROOT}" != "${worker_cwd}" ]; then
    echo "ERROR: ${REPO_ROOT} is the Reviewer's clone. Run this in the project's own checkout." >&2
    exit 1
  fi
  # Empty if the human closed that pane.
  SHELL_PANE="$(jq -r '[.[] | select(.label == "monitor") | .pane_id] | if length == 1 then .[0] else "" end' <<<"${PANES}")"

  # Right after herdr-start, Herdr needs a moment to recognise the agents.
  for _ in $(seq 1 10); do
    [ -z "$(jq -r '.[] | select(.label == "reviewer") | .agent // empty' <<<"${PANES}")" ] || break
    sleep 0.5
    load_panes "${ws}"
  done
  if [ -z "$(jq -r '.[] | select(.label == "reviewer") | .agent // empty' <<<"${PANES}")" ]; then
    echo "ERROR: No agent runs in the 'reviewer' pane (${REVIEWER_PANE}), so nobody would review the new Worker's tasks." >&2
    echo "       If 'just herdr-start' has only just run, wait a moment and try again. Otherwise" >&2
    restart_advice "${ws}"
    exit 1
  fi

  # A new Herdr server restores a saved workspace, with its pane IDs and labels, and resumes the agents
  # itself: without the peer variables, the CLI's flags and the unset prefix (ADR-0010).
  if ! started_by_herdr_start "${REVIEWER_PANE}"; then
    echo "ERROR: The agent in the 'reviewer' pane (${REVIEWER_PANE}) was not started by 'just herdr-start', or that can't be" >&2
    echo "       determined. Herdr probably restored this workspace after a restart; its agents then lack" >&2
    echo "       their variables, flags and the guard against forwarded credentials. To replace them," >&2
    restart_advice "${ws}"
    exit 1
  fi

  number="$(jq -r '[.[].label // empty] as $labels | first(range(2; 1000) | select("worker-\(.)" | IN($labels[]) | not))' <<<"${PANES}")"
  label="worker-${number}"

  json="$(herdr pane split "${worker}" --direction down --cwd "${REPO_ROOT}" --no-focus)"
  NEW_PANE="$(jq -er '.result.pane.pane_id' <<<"${json}")"
  trap close_new_pane EXIT
  herdr pane rename "${NEW_PANE}" "${label}" >/dev/null
  herdr pane run "${NEW_PANE}" "$(peer_env "${NEW_PANE}") && echo '=== WORKER ${number} (${WORKER_AGENT}) | Pane ${NEW_PANE} | Reviewer=${REVIEWER_PANE} ===' && ${WORKER_CMD}"
  trap - EXIT

  echo ""
  echo "Added to the Herdr workspace '${PROJECT_NAME}':"
  printf "  %-8s (%-6s): pane %s  [%s]\n" "${label}" "${WORKER_AGENT}" "${NEW_PANE}" "${REPO_ROOT}"
  echo ""
  echo "Paste this prompt into it, with a task ID from the Captain ('just pick' in the main checkout):"
  echo ""
  echo "  Run work-task on task <id>. You are one of several Workers: the Captain assigns every task ID, so don't run 'just pick' yourself."
}

if [ "${ADD_WORKER}" -eq 1 ]; then
  add_worker "${EXISTING_WS}"
  exit 0
fi

# A server that this script has just started can only have restored them. Its first list already has all.
if [ "${SERVER_STARTED}" -eq 1 ] && [ -n "${EXISTING_WS}" ]; then
  echo "==> Herdr restored the workspace '${PROJECT_NAME}' (${EXISTING_WS}) from before its last stop. Its agents"
  echo "    lack the setup of this script, so it is closed and replaced..."
  for ws in ${EXISTING_WS}; do
    if ! herdr workspace close "${ws}" >/dev/null; then
      echo "ERROR: Could not close the restored workspace. Run 'herdr workspace close ${ws}', then this recipe again." >&2
      exit 1
    fi
  done
  EXISTING_WS=""
fi

# Refuse to spawn a duplicate set of agents if this project's workspace already exists.
if [ -n "${EXISTING_WS}" ]; then
  echo "ERROR: A Herdr workspace labeled '${PROJECT_NAME}' already exists (${EXISTING_WS})." >&2
  echo "       Attach to it by running 'herdr', or close it first with" >&2
  echo "       'herdr workspace close <id>' (or 'just herdr-stop', which also stops the server)." >&2
  exit 1
fi

# Prepare a container-local clone for the Reviewer. Unlike a git worktree, it writes nothing
# into the bind-mounted .git (no container-absolute paths leaking to host Git), lives outside
# the repo (no nested copy for test/lint tools to scan), and only ever sees committed state.
# `--no-local` copies objects through the regular Git transport instead of hardlinking/copying
# the bind-mounted object store directly, which fails with "dubious ownership" on Docker
# Desktop bind mounts.
prepare_reviewer_clone() {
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
}

# Only now: a start that is refused must not touch a clone that the Reviewer may be using.
prepare_reviewer_clone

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

PEER_ENV="$(peer_env "${WORKER_PANE}")"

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
