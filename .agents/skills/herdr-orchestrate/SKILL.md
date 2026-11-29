---
name: herdr-orchestrate
description: >-
  Use when coordinating multiple coding agents across Herdr panes—including
  Worker-to-Reviewer handoffs, parallel taskmd tracks in git worktrees, and
  inspecting sibling agent states. Replaces Superpowers subagent-driven-development
  and dispatching-parallel-agents for this repository.
---

# Multi-Agent Orchestration with Herdr

Use this skill whenever an agent needs to discover sibling panes, spawn a new Worker/Reviewer pane, send a structured handoff, or wait for another agent running inside Herdr.

## Herdr Runtime Environment

Every pane launched inside Herdr inherits:
* `$HERDR_ENV` (`1` when inside Herdr)
* `$HERDR_PANE_ID` (this pane's ID)
* `$HERDR_BIN_PATH` (path to `herdr` binary)
* `$HERDR_SOCKET_PATH` (local Herdr socket)

Panes started via `just herdr-start` also inherit peer pane IDs and standard labels:
* `$WORKER_PANE_ID` (pane labeled `worker`)
* `$REVIEWER_PANE_ID` (pane labeled `reviewer`)
* `$MONITOR_PANE_ID` (pane labeled `monitor`)

If a peer env var is not set (e.g., after a manual pane split), discover the target pane ID by label:
```bash
herdr pane list | jq -r '.result.panes[] | select(.label=="reviewer") | .pane_id'
```

## Essential Herdr CLI Commands

```bash
# 1. Discover panes and their IDs/labels/agent states
herdr pane list

# 2. Split and label a new pane in the current workspace
herdr pane split "$HERDR_PANE_ID" --direction right --no-focus
herdr pane rename <pane_id> "worker-2"

# 3. Run a shell command in a pane (submits with Enter)
herdr pane run <pane_id> "cd /workspaces/project && claude --dangerously-skip-permissions"

# 4. Send a prompt/message to an already-running interactive agent pane
#    Use send-text + explicit enter key for clean TUI submission:
herdr pane send-text "${REVIEWER_PANE_ID}" "<message>"
herdr pane send-keys "${REVIEWER_PANE_ID}" enter

# 5. Read recent output from a sibling pane
herdr pane read <pane_id> --source recent-unwrapped --lines 120

# 6. Wait for a marker or prompt in a pane (timeout in ms)
herdr pane wait-output <pane_id> --match "[REVIEW:" --timeout 300000
```

## Standard Handoff Message Envelopes

Always send concise, single-paragraph structured messages (avoid massive code dumps—put details in the task's `## Worklog` and point the sibling agent to the file and branch!).

### Worker → Reviewer
```text
[HANDOFF:REVIEW] task=<id> branch=task/<id>-<slug> round=<N>/3 worklog=tasks/<file>.md — Please activate the review-task skill, inspect the diff against main, verify just check passes, and reply to pane <worker_pane_id> with [REVIEW:APPROVED], [REVIEW:CHANGES_REQUESTED], or [ESCALATE:BLOCKED].
```

### Reviewer → Worker (Approved)
```text
[REVIEW:APPROVED] task=<id> branch=task/<id>-<slug> round=<N>/3 — Logged in tasks/<file>.md. Ready for human merge.
```

### Reviewer → Worker (Changes Requested)
```text
[REVIEW:CHANGES_REQUESTED] task=<id> branch=task/<id>-<slug> round=<N>/3 — Blocking items logged in tasks/<file>.md under Round <N>/3. Please fix, re-run just check, commit, and re-handoff to pane <reviewer_pane_id>.
```

### Reviewer → Human / Captain (Circuit Breaker Tripped)
```text
[ESCALATE:BLOCKED] task=<id> branch=task/<id>-<slug> round=3/3 — Max review rounds reached. Task marked blocked; deadlock summary logged in tasks/<file>.md. Human decision required.
```

## Parallel Execution Pattern (Captain / Multi-Worker)

When running more than one Worker concurrently:
1. Run `taskmd tracks` to find tasks with zero dependency or `touches:` overlap.
2. Assign **one task per track** to its own git worktree under `.worktrees/task-<id>` (never run two Workers in the same working tree!).
3. Spawn one Herdr pane per Worker (`cd .worktrees/task-<id>` before launching `agy`, `claude`, or `codex`).
4. Keep **one dedicated Reviewer pane** (ideally using a different CLI/model than the Workers) processing `in-review` tasks sequentially in fresh context.
5. Check `herdr pane list` to monitor `working` / `idle` / `blocked` states before sending new messages to a pane—do not interrupt a pane while its state is `working`.
