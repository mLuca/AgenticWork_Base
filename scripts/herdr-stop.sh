#!/usr/bin/env bash
# Stops the Herdr server (`just herdr-stop`), after closing this project's workspace.
#
# A new Herdr server restores the saved workspaces and resumes their agents by itself, without the
# variables, flags and `unset` prefix that herdr-start.sh gives them. A closed workspace isn't restored.
# Workspaces of other projects stay saved.
#
# This isn't a mode of herdr-start.sh because nothing may keep a server from being stopped: that script
# runs guards first, and tells the user to stop a server that fails them. So there is no `set -e` either:
# whatever goes wrong before the stop is only a warning.
#
# In a Herdr pane the stop ends the pane this script runs in, and with it the terminal. There it prints
# what it is going to do, and does it in a new session that writes to a log file. In any other terminal
# it returns when the server is down.
#
# Usage:
#   bash ./scripts/herdr-stop.sh
#   bash ./scripts/herdr-stop.sh --close-and-stop [<workspace id>]...    (internal: the part after the output)
set -uo pipefail

# true, false, or nothing if Herdr doesn't tell.
server_running() {
  herdr status server --json 2>/dev/null | jq -r '.running | booleans' 2>/dev/null
}

close_and_stop() {
  local ws
  for ws in "$@"; do
    if ! herdr workspace close "${ws}" >/dev/null; then
      echo "WARNING: Could not close the workspace ${ws}. The next Herdr server will restore it;" >&2
      echo "         'just herdr-start' then replaces it, but plain 'herdr' opens it with resumed agents." >&2
    fi
  done
  if ! herdr server stop; then
    echo "ERROR: The Herdr server could not be stopped." >&2
    return 1
  fi
  for _ in $(seq 1 50); do
    if [ "$(server_running)" != true ]; then
      echo "==> Herdr server stopped."
      return 0
    fi
    sleep 0.2
  done
  echo "ERROR: The Herdr server is still running 10 seconds after the stop." >&2
  return 1
}

if [ "${1:-}" = --close-and-stop ]; then
  shift
  close_and_stop "$@"
  exit
fi

if ! command -v herdr >/dev/null 2>&1; then
  echo "ERROR: 'herdr' is not installed in PATH. Run this inside the devcontainer." >&2
  exit 1
fi

if [ "$(server_running)" = false ]; then
  echo "==> No Herdr server is running."
  exit 0
fi

# The project's name, as in herdr-start.sh: the main checkout's folder, also from a task worktree.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GIT_COMMON="$(git -C "${REPO_ROOT}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
if [ "${GIT_COMMON##*/}" = .git ]; then
  REPO_ROOT="${GIT_COMMON%/.git}"
fi
PROJECT_NAME="$(basename "${REPO_ROOT}")"

WORKSPACES=()
if IDS="$(herdr workspace list | jq -er --arg label "${PROJECT_NAME}" \
  '[.result.workspaces[] | select(.label == $label) | .workspace_id // error("no workspace_id")] | join(" ")')"; then
  read -ra WORKSPACES <<<"${IDS}"
else
  echo "WARNING: Could not read the workspaces from 'herdr workspace list', so none is closed. The next Herdr" >&2
  echo "         server will restore them; 'just herdr-start' then replaces the one of this project, but" >&2
  echo "         plain 'herdr' opens it with resumed agents." >&2
fi

if [ "${#WORKSPACES[@]}" -gt 0 ]; then
  echo "==> Closing the Herdr workspace '${PROJECT_NAME}' (${WORKSPACES[*]}) and stopping the server..."
else
  echo "==> Stopping the Herdr server (it has no workspace '${PROJECT_NAME}' to close)..."
fi

if [ -z "${HERDR_PANE_ID:-}" ]; then
  close_and_stop ${WORKSPACES[@]+"${WORKSPACES[@]}"}
  exit
fi

LOG="${XDG_CONFIG_HOME:-${HOME}/.config}/herdr/herdr-stop.log"   # next to herdr-server.log
if ! : 2>/dev/null >"${LOG}"; then
  LOG=/dev/null
fi
echo "    This ends this pane too. If the server doesn't stop, look into ${LOG}"
setsid bash "${BASH_SOURCE[0]}" --close-and-stop ${WORKSPACES[@]+"${WORKSPACES[@]}"} </dev/null >"${LOG}" 2>&1 &
