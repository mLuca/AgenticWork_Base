---
name: work-task
description: >-
  Use when acting as a Worker agent executing a driangle/taskmd task from tasks/.
  Guides claiming a task, TDD implementation, running just check, updating the
  worklog, and handing off to a Reviewer pane via Herdr. Replaces Superpowers
  executing-plans for this repository.
---

# Execute a `taskmd` Task (Worker Role)

Use this skill when implementing a task from `tasks/`. Compose it with the global Superpowers craft skills (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`).

<HARD-GATE>
1. Never work directly on `main`. Always work on a task branch (or isolated git worktree when running in parallel).
2. Never hand off a task to review without freshly running `just check` and observing exit code 0.
3. Never expand scope silently; record unrelated bugs/ideas as new `pending` tasks in `tasks/`.
</HARD-GATE>

## Procedure

### 1. Select & Claim Task
* If not assigned a specific task ID, run `taskmd next` to pick the highest-priority unblocked `pending` task.
* Read the full task file, its linked `docs/specs/` file, `docs/architecture.md`, and any referenced ADRs in `docs/adr/`.
* Create a dedicated branch `task/<id>-<slug>` (or a git worktree under `.worktrees/task-<id>` via Superpowers `using-git-worktrees` if parallel workers are active).
* Mark the task in progress and record your claim in the worklog:
  ```bash
  taskmd set <id> --status in-progress
  taskmd worklog <id> --add "Worker (<cli>) claimed task on branch task/<id>-<slug>"
  ```

### 2. Implement with Craft Discipline
* Follow Superpowers **`test-driven-development`**: write a failing test first, verify it fails for the right reason, write minimal code to pass, then refactor.
* If tests fail unexpectedly or behavior is unclear, invoke Superpowers **`systematic-debugging`** rather than guessing.
* Keep diffs tightly scoped to the task's Acceptance Criteria and `touches:` list.
* Update `docs/architecture.md` (or add/update an ADR) if the task changed system structure or invariants.

### 3. Deterministic Verification Gate
* Run the task's targeted Verification commands AND the full repo gate:
  ```bash
  just check
  ```
* Follow Superpowers **`verification-before-completion`**: do not trust memory or earlier runs—verify fresh output after your final edit.
* Commit all code changes cleanly on the task branch (no stray debug files).

### 4. Hand Off to Reviewer via Herdr
The Reviewer inspects a **separate clone that only sees committed state**, so the handoff metadata must be committed *before* you notify the Reviewer.
* Record the handoff, then commit the task state (the worklog lives in `tasks/.worklogs/`, which is untracked until added):
  ```bash
  taskmd set <id> --status in-review
  taskmd worklog <id> --add "Worker (Round N/3): branch=task/<id>-<slug>, just check passed, handed off to Reviewer"
  git add tasks/
  git commit -m "chore(tasks): hand off task <id> for review (round N/3)"
  git rev-parse HEAD   # commit SHA to send in the handoff
  ```
* Use the `herdr-orchestrate` skill to send `[HANDOFF:REVIEW]` to `$REVIEWER_PANE_ID` (falling back to the pane labeled `reviewer` in `herdr pane list`). The message MUST include the task ID, branch, commit SHA, review round (`Round 1/3`, `Round 2/3`, or `Round 3/3`), and the **absolute path of your working tree** (`$PWD` at the repo root; `$WORKER_REPO_ROOT` for the default single-Worker setup, or `.worktrees/task-<id>` when running in parallel). Reviewers read and write task state in that tree.

### 5. Respond to Review Feedback
The Reviewer writes its verdict (worklog entry, `approved`/`blocked` tag or status) into **your** working tree via `taskmd -d`. As soon as a verdict arrives, commit it so it is not lost:
```bash
git add tasks/
git commit -m "chore(tasks): record review round N verdict for task <id>"
```
* When the Reviewer returns `[REVIEW:CHANGES_REQUESTED]`, follow Superpowers **`receiving-code-review`**:
  * Read every blocking item carefully; push back with technical evidence if a critique contradicts the spec or an ADR.
  * Fix all valid blocking issues via TDD, re-run `just check`, commit, then repeat Step 4 for the next round (a new worklog entry and `[HANDOFF:REVIEW]`).
* When the Reviewer returns `[REVIEW:APPROVED]`, commit the verdict as above, then stop and report completion so the human can perform the final merge (or follow Superpowers `finishing-a-development-branch` if instructed).
* If the Reviewer returns `[ESCALATE:BLOCKED]` (after Round 3), commit the verdict as above and stop immediately—do not keep iterating without human input.
