---
name: work-task
description: >-
  Use when acting as a Worker agent executing a driangle/taskmd task from tasks/.
  Guides claiming an assigned task from a fresh main, TDD implementation, the
  just handoff / just record-verdict lifecycle recipes, FOLLOW-UP logging, and
  Herdr handoff to a Reviewer pane. Replaces Superpowers executing-plans for
  this repository.
---

# Execute a `taskmd` Task (Worker Role)

Use this skill when implementing a task from `tasks/`. Compose it with the global Superpowers craft skills (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`). The lifecycle follows ADR-0006: `main` only holds `pending` and `completed` tasks, and every state change in between happens on your task branch.

<HARD-GATE>
1. Never commit to local `main`. Always work on a `task/<id>-<slug>` branch (or an isolated git worktree when running in parallel).
2. Never hand off without a fresh passing gate: `just handoff` runs it for you (`just check`, or `just check-template` in `AgenticWork_Base`) and refuses on failure.
3. Never expand scope silently and never create task files yourself: record unrelated bugs/ideas as `FOLLOW-UP: <description>` worklog entries for the Captain.
4. Only set `completed` through `just record-verdict <id> complete` after `[REVIEW:APPROVED]`.
</HARD-GATE>

## Procedure

### 1. Get an Assignment and a Fresh `main`
* Work on the task ID the **Captain** assigned you. Only a single standalone Worker may pick its own task, and only from an up-to-date `main` (`taskmd next`; in `AgenticWork_Base` use `just next-template`, never plain `taskmd next`, which recommends derived-project task `001`).
* Check `main` freshness before branching:
  ```bash
  git fetch origin main && git rev-list --count main..origin/main   # must print 0 (fast-forward main first if not)
  ```
  In Tier 0 (no container `GH_TOKEN`) the fetch may fail: say so, and ask the human to confirm they ran `git pull --ff-only` on the host after the last merge before you branch.
* Read the full task file, its linked `docs/specs/` file, `docs/architecture.md`, and any referenced ADRs in `docs/adr/`.

### 2. Claim on the Task Branch
* Create `task/<id>-<slug>` from `main` (or a worktree under `.worktrees/task-<id>` via Superpowers `using-git-worktrees` when parallel Workers are active).
* Mark the task in progress, log the claim, and **commit it right away** so `just active` shows it to everyone:
  ```bash
  taskmd set <id> --status in-progress
  taskmd worklog <id> --add "Worker (<cli>) claimed task on branch task/<id>-<slug>"
  git add tasks/ && git commit -m "chore(tasks): claim task <id>"
  ```

### 3. Implement with Craft Discipline
* Follow Superpowers **`test-driven-development`**: write a failing test first, verify it fails for the right reason, write minimal code to pass, then refactor.
* If tests fail unexpectedly or behavior is unclear, invoke Superpowers **`systematic-debugging`** rather than guessing.
* Keep diffs tightly scoped to the task's Acceptance Criteria and `touches:` list.
* Out-of-scope discoveries: `taskmd worklog <id> --add "FOLLOW-UP: <description>"`. The Captain promotes them into tasks on a `plan/<slug>` branch.
* Update `docs/architecture.md` (or add/update an ADR) if the task changed system structure or invariants.

### 4. Verify and Commit
* Run the task's targeted Verification commands (`taskmd verify <id>` when defined) and the full gate (`just check`, or `just check-template` in `AgenticWork_Base`).
* Follow Superpowers **`verification-before-completion`**: do not trust memory or earlier runs—verify fresh output after your final edit.
* Commit all code changes cleanly on the task branch (no stray debug files). `just handoff` refuses while anything outside `tasks/` is uncommitted.

### 5. Hand Off to Reviewer via Herdr
The Reviewer inspects a **separate clone that only sees committed state**, so the handoff metadata must be committed *before* you notify it. One recipe does all of it:
```bash
envelope="$(just handoff <id> <round> "<what you tested, what you did not run>")"
```
`just handoff` re-runs the gate, removes a stale `approved` tag on rounds 2–3, sets `in-review`, logs `Worker (Round N/3): ...`, commits `tasks/` (worklogs included), and prints the `[HANDOFF:REVIEW]` envelope with the task ID, branch, commit SHA, round, and your **absolute working-tree path** (`worktree=`). It refuses a round that was already handed off.

Send the envelope with the `herdr-orchestrate` skill to `$REVIEWER_PANE_ID` (falling back to the pane labeled `reviewer` in `herdr pane list`).

### 6. Respond to Review Feedback
The Reviewer writes its verdict (worklog entry, tag or status) into **your** working tree with `just verdict` and never commits there. As soon as a verdict arrives, commit it:
```bash
just record-verdict <id>
```
* **`[REVIEW:CHANGES_REQUESTED]`** (status is back to `in-progress`): follow Superpowers **`receiving-code-review`**. Read every blocking item; push back with technical evidence if a critique contradicts the spec or an ADR. Fix valid items via TDD, commit, then `just handoff <id> <next round>` and send the new envelope.
* **`[REVIEW:APPROVED]`**: make completion the branch's final commit, then stop and report so the human can push, review, and merge:
  ```bash
  just record-verdict <id> complete   # status: completed, tag approved kept; refuses without approved or with unreviewed changes
  ```
  Merging the PR marks the task `completed` on `main` atomically; CI rejects `completed` without `approved`.
* **`[ESCALATE:BLOCKED]`** (after Round 3): run `just record-verdict <id>` and stop immediately—do not keep iterating without human input.
* **Human requests changes on the PR** after completion: set the task back with `taskmd set <id> --status in-progress --remove-tag approved`, commit, fix, and hand off the next round (after Round 3 there is none: escalate to the human).
