---
name: herdr-orchestrate
description: >-
  Use when coordinating multiple coding agents across Herdr panes—including
  Worker-to-Reviewer handoffs, the Captain's pick and cleanup loop, parallel
  taskmd tracks in git worktrees, and inspecting sibling agent states. Replaces Superpowers subagent-driven-development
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
* `$WORKER_PANE_ID` (the pane labeled `worker`; in a pane added by `just herdr-add-worker`, that pane itself). In the Reviewer's pane it is always the first Worker
* `$REVIEWER_PANE_ID` (pane labeled `reviewer`)
* `$MONITOR_PANE_ID` (pane labeled `monitor`)
* `$WORKER_REPO_ROOT` (the main checkout; Workers work in `.worktrees/task-<id>` below it)
* `$REVIEW_CLONE` (the Reviewer's container-local clone; sees committed state only)

If a peer env var is not set (e.g., after a manual pane split), discover the target pane ID by label:
```bash
herdr pane list | jq -r '.result.panes[] | select(.label=="reviewer") | .pane_id'
```

## Essential Herdr CLI Commands

```bash
# 1. Discover panes and their IDs/labels/agent states
herdr pane list

# 2. Add another Worker pane to the running workspace (labels it, sets the peer variables, applies the guards)
just herdr-add-worker [<cli>]

# 3. Run a shell command in a pane (submits with Enter)
herdr pane run <pane_id> "<command>"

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

* **Task state** (status, tags, worklog under `tasks/.worklogs/`) lives in the **Worker's worktree** (`.worktrees/task-<id>`) on its task branch; `main` only holds `pending` and `completed` (ADR-0006). The Reviewer writes its verdict there with `just verdict` (built on `taskmd -d "<worker-tree>/tasks" ...`), which never commits; the Worker commits it with `just record-verdict` as soon as the verdict arrives.
* `just active` shows every local `task/*` branch with the status committed on it: use it, not `taskmd status` on `main`, to see in-flight work.
* **Code under review** is read from the Reviewer's clone (`$REVIEW_CLONE`) at the committed SHA in the handoff.
* Always include the Worker's absolute tree path (`worktree=`) in handoffs so the Reviewer targets the right tree.

## Standard Handoff Message Envelopes

Always send concise, single-paragraph structured messages (avoid massive code dumps—put details in the task's worklog and point the sibling agent to the file, branch, and commit!). Do not hand-write them: `just handoff` and `just verdict` print the exact envelope on stdout after recording and (for handoffs) committing the state, so capture and send it:
```bash
envelope="$(just handoff <id> <round> "<note>")"                       # Worker; read what it says about /clear
herdr agent wait "${REVIEWER_PANE_ID}" --until idle --until done --timeout 300000
# Only if just handoff said "Send /clear to the Reviewer first":
herdr agent prompt "${REVIEWER_PANE_ID}" "/clear"
herdr agent wait "${REVIEWER_PANE_ID}" --until idle --until done --timeout 300000
# Always:
herdr agent prompt "${REVIEWER_PANE_ID}" "${envelope}"

reply="$(WORKER_TREE=<worktree> just verdict <id> <kind> <round> "<summary>")"   # Reviewer
herdr agent wait <worker_pane_id> --until idle --until done --timeout 300000   # the pane ID named in the handoff
herdr agent prompt <worker_pane_id> "${reply}"
```
`/clear` gives the Reviewer a fresh context for each task, and works in `agy`, `claude` and `codex`. Never send it when `just handoff` says not to: several Workers share the Reviewer, and it would wipe a review that is under way, even while the pane is `idle`.

The Reviewer always replies to the pane ID at the end of the `[HANDOFF:REVIEW]` envelope: several Workers can share one Reviewer, and `$WORKER_PANE_ID` means only the first. Use `$WORKER_PANE_ID` only for a handoff that names no pane.

The formats below are what the recipes print.

### Worker → Reviewer
```text
[HANDOFF:REVIEW] task=<id> branch=task/<id>-<slug> commit=<sha> round=<N>/3 worktree=<abs path of Worker tree> gate=<recipe> passed at <gate sha> — Please activate the review-task skill: read task state via `taskmd -d <worktree>/tasks`, review commit <sha> in your clone, rely on that gate run and repeat neither it nor a linter or whole test file that it covers, unless the skill names a reason, record the verdict with `WORKER_TREE=<worktree> just verdict <id> <approve|changes|block> <N> "<summary>"`, and reply to pane <worker_pane_id> with the envelope it prints.
```

`<gate sha>` is the commit the gate ran on; `<sha>` adds only the task state. Where `just publish` can't push (no token, or `github.tier` below 2), the envelope asks the Reviewer to repeat the gate instead.

### Reviewer → Worker (Approved)
```text
[REVIEW:APPROVED] task=<id> branch=task/<id>-<slug> round=<N>/3 — Verdict recorded in your tree (worklog + tag approved). Run `just record-verdict <id> complete` to commit status completed as the branch's final commit; then it is ready for human merge.
```
"Ready for human merge" means the Worker publishes it next: `just publish <id>`, then `just pr-status <id>` (`work-task` step 7). The human then merges it, with `github.merge_gate: approval` after approving it on GitHub. In Captain mode the host Captain does both with `captain.sh merge`. The Reviewer's verdict is not that approval, and no agent in the container approves or merges.

### Reviewer → Worker (Changes Requested)
```text
[REVIEW:CHANGES_REQUESTED] task=<id> branch=task/<id>-<slug> round=<N>/3 — Blocking items recorded in your tree's worklog for task <id> (Round <N>/3). Run `just record-verdict <id>`, fix them, then `just handoff <id> <N+1>` and send the new envelope to pane <reviewer_pane_id>.
```

### Reviewer → Worker and Human / Captain (Circuit Breaker Tripped)
Send the same message to the Worker pane (so it commits the `blocked` status with `just record-verdict <id>` and stops) and to the Captain/User pane.
```text
[ESCALATE:BLOCKED] task=<id> branch=task/<id>-<slug> round=3/3 — Task marked blocked; the deadlock summary is in the worklog for task <id> in your tree. Worker: run `just record-verdict <id>` and stop. Human decision required.
```
In Captain mode the host Captain may decide what the approved spec, the task or the human's request already answers. Everything else goes to the human.

### After Publication (Worker → Captain / Human)
`just publish`, `just pr-status` and `just reopen` print one envelope line each. With a captain pane, the Worker forwards the ones marked with a star; without one, it reports them in its own pane, where the human or a host Captain reads them.
```text
  [PR:OPENED] task=<id> branch=<branch> pr=<url>                     draft PR opened or refreshed
* [CI:GREEN] task=<id> branch=<branch> pr=<url>                      all checks passed; PR marked ready for the human, or left a draft with pr.ready_on_green=false
  [CI:RED] failed=<names> task=<id> branch=<branch> pr=<url>         Worker runs just reopen
  [PR:CONFLICT] task=<id> branch=<branch> pr=<url>                   Worker runs just reopen
* [CI:TIMEOUT] task=<id> branch=<branch> pr=<url> — <reason>         the human looks at CI
  [TASK:REOPENED] task=<id> next_round=<N>                           back to in-progress, then a new handoff
* [ESCALATE:BLOCKED] task=<id> branch=<branch> round=3/3 — ...       no round left, the human decides
```

## Captain Loop

**"Captain" in this skill always means the dispatcher role,** which picks and assigns tasks. It includes no right to approve or merge. *Captain mode* is something else: a mode of an assistant on the host (`AGENTS.md` §3, `captain` skill). Such a *host Captain* is the dispatcher during its run, and may also merge, only with `captain.sh merge`. A captain pane in the container never merges.

**A dispatcher on the host,** a host Captain or a Buddy that the human asked to dispatch, runs none of the commands below in the shared checkout itself. From the host Captain's registered clone, `captain.sh exec <recipe>` runs a `just` recipe in the container's main checkout, and `captain.sh herdr <arguments>` the container's `herdr`:
```bash
bash <clone>/scripts/captain.sh exec --key <run key> pick
bash <clone>/scripts/captain.sh herdr --key <run key> agent prompt <pane_id> '<message>'
```
`--key` is needed while a run is active and comes first. Without a run, leave it out. A Buddy has no key, so during somebody else's run it can't dispatch. The key never goes into a message. The peer variables such as `$REVIEWER_PANE_ID` don't exist on the host: read the pane IDs from `pane list`. You have no pane yourself, so have the agents report in theirs, and read them there.

One **Captain** (the human, a dedicated captain pane, or a host Captain) is the single dispatcher when more than one Worker runs (ADR-0006). A single Worker/Reviewer pair needs no Captain: the Worker runs the same recipes itself (`work-task` step 1). From the **main checkout**, inside the container:
1. Choose a free Worker: its previous PR is green, merged or closed, and the other conditions [below](#a-fresh-context-for-each-worker-task) hold.
2. `just cleanup-merged` removes the worktrees, branches and Reviewer-clone leftovers of merged PRs. It keeps and lists everything dirty, unmerged or in use. Never run it (or `git worktree prune`) on the host: worktrees are registered with container paths, which do not exist there.
3. `just pick` syncs `main` and prints the next eligible task ID. It skips tasks tagged `human`, tasks in flight, and tasks whose `touches:` overlap an in-flight task, so two open PRs never edit the same paths. Exit 2 means nothing is eligible, or **`pr.max_open` agent PRs are already open** (the limit in `.agenticwork.json`, 2 by default): report the reason and wait for the human.
4. Send that Worker `/clear` and wait until it is idle again.
5. Assign that **one explicit task ID** in the Worker's prompt and wait until `just active` shows its claim before you pick again: `pick` can only skip what already has a branch. Parallel Workers never pick for themselves. The Worker creates its worktree with `just start-task <id>`; never run two Workers in the same working tree.
6. Repeat for the next free Worker. `taskmd tracks` (`just tracks-template` in `AgenticWork_Base`) previews which tasks can run side by side, and `just active` shows what is in flight.

**Private repository without a token (Tier 0):** `pick`, `start-task` and `sync-main` exit 3, because the container cannot fetch. After each merge, ask the human to run `git pull --ff-only` on the host, then use `just pick --offline` and `just start-task --offline <id>`. `just cleanup-merged` still removes branches that `origin/main` contains as last fetched, and lists the rest. In a public repository without a token, run `just sync-main` before it.

### A Fresh Context for Each Worker Task

A Worker should not carry file contents and decisions from one task into the next. Send it `/clear` before every task except the first after its CLI started, and only if all of this holds:
* Its previous PR reached `[CI:GREEN]`, or is merged or closed. The pane state alone proves nothing: a Worker that waits for a verdict is `idle` too.
* The pane is `idle` or `done` in `herdr pane list`.
* Nothing the Worker started is still running there. Its CLI shows background commands on the screen: `herdr agent read <worker_pane_id> --source visible`.

**Never send it within a task:** review rounds, red CI and `just reopen` need what the Worker remembers. A Worker that stopped on `[ESCALATE:BLOCKED]` keeps its context until the human has decided about that task.

```bash
# Step 4
herdr agent wait <worker_pane_id> --until idle --until done --timeout 300000
herdr agent prompt <worker_pane_id> "/clear"
herdr agent wait <worker_pane_id> --until idle --until done --timeout 300000
# Step 5
herdr agent prompt <worker_pane_id> "<assignment>"
```

After `/clear` the Worker knows nothing about its role, and its shell can still be in the folder of its last worktree, which `just cleanup-merged` may have removed. So the assignment stands on its own. Leave out backticks, `$`, backslashes and double quotes, which the shell would interpret, and for a CLI that has just started also the words about the cleared context:
```text
You are a Worker in pane <worker_pane_id>; your context was just cleared on purpose. The Captain assigns you task <id>. Follow AGENTS.md and the work-task skill: go to the main checkout <abs path>, run just start-task <id> there, then work only in its worktree. The Reviewer is in pane <reviewer_pane_id>. Points to watch: <what the task file does not say, or none>. At the end, report the PR URL <to pane captain_pane_id, or here>, then stop and take no other task.
```

If a PR needs changes after its Worker was cleared (a request by the human, or a conflict), assign that task again to a free Worker, without `just pick`. Say in the assignment that the task is already published, and add the PR and the reason: the Worker then runs `just reopen` instead of claiming the task (`work-task` step 2). The task file and the worklog hold the rest.

**When `/clear` is not enough:** after a container rebuild, a CLI update (unless that CLI was restarted in its pane), or a change to agent settings or guards, and when a pane stays stuck, the human restarts the workspace while no Worker is within a task (`README.md`, "Stopping and restarting").

## Panes for Several Workers

1. Add each further Worker with **`just herdr-add-worker [<cli>]`**, from any terminal in the container. It splits a pane `worker-2`, `worker-3`, … off the `worker` pane, starts the CLI in the main checkout with the right peer variables, and prints a prompt to send with a task ID from the Captain. It stops without creating a pane if the workspace, the `worker` or `reviewer` pane, or the Reviewer's agent is missing. The Worker changes to its worktree after `just start-task`.
2. Keep **one dedicated Reviewer pane** (ideally using a different CLI/model than the Workers) processing `in-review` tasks sequentially, each in a fresh context (`/clear` before round 1, see above); it reads each Worker's tree path from the handoff.
3. Check `herdr pane list` to monitor `working` / `idle` / `done` / `blocked` states before sending new messages to a pane—do not interrupt a pane while its state is `working`.
