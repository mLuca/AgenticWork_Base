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

Panes started via `just herdr-start` also inherit peer pane IDs, standard labels, and the checkout paths:
* `$WORKER_PANE_ID` (pane labeled `worker`)
* `$REVIEWER_PANE_ID` (pane labeled `reviewer`)
* `$MONITOR_PANE_ID` (pane labeled `monitor`)
* `$WORKER_REPO_ROOT` (the Worker's working tree and canonical home of task state)
* `$REVIEW_CLONE` (the Reviewer's container-local clone; sees committed state only)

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

# 4. Wait until the peer agent is ready, then submit a prompt (handles bracketed paste + Enter)
herdr agent wait "${REVIEWER_PANE_ID}" --until idle --until done --timeout 300000
herdr agent prompt "${REVIEWER_PANE_ID}" "<message>"

# 5. Read recent output from a sibling agent or pane
herdr agent read "${REVIEWER_PANE_ID}" --source recent-unwrapped --lines 120
herdr pane read <pane_id> --source recent-unwrapped --lines 120

# 6. Wait for a marker or prompt in a pane (timeout in ms)
herdr pane wait-output <pane_id> --match "[REVIEW:" --timeout 300000
```

### Prompting rules (`herdr agent prompt`)
* The target can be a pane ID or a live agent name. Panes started by `just herdr-start` are detected automatically and addressable by pane ID.
* `agent prompt` can submit to an agent that is still `working`, and that input may be absorbed into its current turn. Run `herdr agent wait <target> --until idle --until done` first.
* If the target is `blocked`, `agent prompt` fails with `agent_blocked` and sends nothing. Inspect it with `herdr agent read <target> --lines 80` and escalate to the human; never answer a blocked peer's approval dialog by sending keys on your own.
* A `timeout` or `agent_prompt_stalled` error does **not** prove that nothing was sent. Run `herdr agent read` before retrying, or the same handoff is submitted twice.
* Do not use `--wait` to wait for a *verdict*; the Reviewer replies with its own `herdr agent prompt`.

## Task State Ownership

* **Task state** (status, tags, worklog under `tasks/.worklogs/`) lives in the **Worker's working tree** on its task branch; `main` only holds `pending` and `completed` (ADR-0006). The Reviewer writes its verdict there with `just verdict` (built on `taskmd -d "<worker-tree>/tasks" ...`), which never commits; the Worker commits it with `just record-verdict` as soon as the verdict arrives.
* `just active` shows every local `task/*` branch with the status committed on it: use it, not `taskmd status` on `main`, to see in-flight work.
* **Code under review** is read from the Reviewer's clone (`$REVIEW_CLONE`) at the committed SHA in the handoff.
* Always include the Worker's absolute tree path (`worktree=`) in handoffs so the Reviewer targets the right tree, including parallel Workers under `.worktrees/task-<id>`.

## Standard Handoff Message Envelopes

Always send concise, single-paragraph structured messages (avoid massive code dumps—put details in the task's worklog and point the sibling agent to the file, branch, and commit!). Do not hand-write them: `just handoff` and `just verdict` print the exact envelope on stdout after recording and (for handoffs) committing the state, so capture and send it:
```bash
envelope="$(just handoff <id> <round> "<note>")"                       # Worker
herdr agent wait "${REVIEWER_PANE_ID}" --until idle --until done --timeout 300000
herdr agent prompt "${REVIEWER_PANE_ID}" "${envelope}"

reply="$(WORKER_TREE=<worktree> just verdict <id> <kind> <round> "<summary>")"   # Reviewer
herdr agent prompt "${WORKER_PANE_ID}" "${reply}"
```
The formats below are what the recipes print.

### Worker → Reviewer
```text
[HANDOFF:REVIEW] task=<id> branch=task/<id>-<slug> commit=<sha> round=<N>/3 worktree=<abs path of Worker tree> — Please activate the review-task skill: read task state via `taskmd -d <worktree>/tasks`, review commit <sha> in your clone, verify `just <gate>` passes, record the verdict with `WORKER_TREE=<worktree> just verdict <id> <approve|changes|block> <N> "<summary>"`, and reply to pane <worker_pane_id> with the envelope it prints.
```

### Reviewer → Worker (Approved)
```text
[REVIEW:APPROVED] task=<id> branch=task/<id>-<slug> round=<N>/3 — Verdict recorded in your tree (worklog + tag approved). Run `just record-verdict <id> complete` to commit status completed as the branch's final commit; then it is ready for human merge.
```

### Reviewer → Worker (Changes Requested)
```text
[REVIEW:CHANGES_REQUESTED] task=<id> branch=task/<id>-<slug> round=<N>/3 — Blocking items recorded in your tree's worklog for task <id> (Round <N>/3). Run `just record-verdict <id>`, fix them, then `just handoff <id> <N+1>` and send the new envelope to pane <reviewer_pane_id>.
```

### Reviewer → Worker and Human / Captain (Circuit Breaker Tripped)
Send the same message to the Worker pane (so it commits the `blocked` status with `just record-verdict <id>` and stops) and to the Captain/User pane.
```text
[ESCALATE:BLOCKED] task=<id> branch=task/<id>-<slug> round=3/3 — Task marked blocked; the deadlock summary is in the worklog for task <id> in your tree. Worker: run `just record-verdict <id>` and stop. Human decision required.
```

## Parallel Execution Pattern (Captain / Multi-Worker)

When running more than one Worker concurrently, one **Captain** (the human or a dedicated captain pane) is the single dispatcher (ADR-0006):
1. On an up-to-date `main` (the human runs `git pull --ff-only` on the host after every merge), run `taskmd tracks` (`just tracks-template` in `AgenticWork_Base`) to find tasks with zero dependency or `touches:` overlap, and `just active` to skip tasks already claimed on a branch.
2. Assign **one explicit task ID per track** in the Worker's prompt; parallel Workers never self-claim with `taskmd next`. Give each assignment to its own git worktree under `.worktrees/task-<id>` (never run two Workers in the same working tree!). Create and prune these worktrees from inside the container only: they record container-absolute paths, which host Git cannot resolve.
3. Spawn one Herdr pane per Worker (`cd .worktrees/task-<id>` before launching `agy`, `claude`, or `codex`).
4. Keep **one dedicated Reviewer pane** (ideally using a different CLI/model than the Workers) processing `in-review` tasks sequentially in fresh context; it reads each Worker's tree path from the handoff.
5. Check `herdr pane list` to monitor `working` / `idle` / `blocked` states before sending new messages to a pane—do not interrupt a pane while its state is `working`.
