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
* Ensure `git status` is clean of stray debug files and commit your changes cleanly on the task branch.

### 4. Hand Off to Reviewer via Herdr
* Update task status to `in-review` and log the handoff:
  ```bash
  taskmd set <id> --status in-review
  taskmd worklog <id> --add "Worker (Round N/3): branch=task/<id>-<slug>, just check passed, handed off to Reviewer"
  ```
* Include commit range, what changed and why, exact verification commands run, and review round (`Round 1/3`, `Round 2/3`, or `Round 3/3`).
* Use the `herdr-orchestrate` skill to send a `[HANDOFF:REVIEW]` message to `$REVIEWER_PANE_ID` (falling back to the pane labeled `reviewer` in `herdr pane list` if unset), passing `$HERDR_PANE_ID` as the reply-to pane.

### 5. Respond to Review Feedback
* When the Reviewer returns `[REVIEW:CHANGES_REQUESTED]`, follow Superpowers **`receiving-code-review`**:
  * Read every blocking item carefully; push back with technical evidence if a critique contradicts the spec or an ADR.
  * Fix all valid blocking issues via TDD, re-run `just check`, commit, log the next round in `## Worklog`, and re-send `[HANDOFF:REVIEW]`.
* When the Reviewer returns `[REVIEW:APPROVED]`, stop and report completion so the human can perform the final merge (or follow Superpowers `finishing-a-development-branch` if instructed).
* If the Reviewer returns `[ESCALATE:BLOCKED]` (after Round 3), stop immediately—do not keep iterating without human input.
