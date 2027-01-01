---
name: work-task
description: >-
  Use when acting as a Worker agent executing a driangle/taskmd task from tasks/.
  Guides picking or claiming a task in its own worktree, TDD implementation, the
  just handoff / just record-verdict lifecycle recipes, FOLLOW-UP logging, Herdr
  handoff to a Reviewer pane, and publishing the approved branch as a PR with
  green CI. Replaces Superpowers executing-plans for this repository.
---

# Execute a `taskmd` Task (Worker Role)

Use this skill when implementing a task from `tasks/`. Compose it with the global Superpowers craft skills (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`). The lifecycle follows ADR-0006 and ADR-0012: `main` only holds `pending` and `completed` tasks, every state change in between happens on your task branch, you publish the approved branch yourself, and you never approve or merge a PR: the human does, or a host Captain (an assistant on the host in Captain mode, ADR-0015). In this skill, "Captain" alone means the dispatcher who assigns tasks.

<HARD-GATE>
1. Never commit to local `main`. Always work in the task's own worktree on a `task/<id>-<slug>` branch, both created by `just start-task`, even when you are the only Worker.
2. Never hand off without a fresh passing gate: `just handoff` runs it for you (`just check`, or `just check-template` in `AgenticWork_Base`) and refuses on failure. The Reviewer relies on that run.
3. Never expand scope silently and never create task files yourself: record unrelated bugs/ideas as `FOLLOW-UP: <description>` worklog entries for the Captain.
4. Only set `completed` through `just record-verdict <id> complete` after `[REVIEW:APPROVED]`.
5. Only the recipes push and call GitHub. Never run `git push` or `gh` yourself, never read `.env`, and never merge a PR.
</HARD-GATE>

## Exit Codes of the Git and GitHub Recipes

| Code | Meaning | What you do |
| :--- | :--- | :--- |
| 0 | Success | Continue |
| 1 | Error, or red CI, a conflict or a timeout from `pr-status` | Read the message and the envelope |
| 2 | Nothing to do, or waiting for the human (`pick`) | Stop and report the reason |
| 3 | Needs the host: no usable token (Tier 0), a write while `github.tier` is below 2, `main` not verifiably protected (with `github.merge_gate: approval` also when the approval rule is missing), or a push that changes `.github/workflows/` | Give the human the printed commands and wait. Do not work around it |

## Procedure

### 1. Get a Task and a Worktree
Run these from the **main checkout**, not from an old task worktree:
```bash
cd "$WORKER_REPO_ROOT"     # the main checkout; an old worktree may be gone
just cleanup-merged        # only without an assigned ID: removes what was merged since; keeps anything dirty, unmerged or in use
just pick                  # only without an assigned ID: prints the next task ID, or exits 2 with the reason
just start-task <id>       # syncs main, creates or reuses .worktrees/task-<id>, prints its path last
cd .worktrees/task-<id>
```
* Your context may be new: the Captain sends `/clear` before each new task, never within one. Rely on the task file and the worklog, not on what you remember of other tasks.
* Work on the task ID the **Captain** assigned you. Only a single standalone Worker may use `just pick`; it already skips `human` tasks, tasks in flight, overlapping `touches:`, and task `001` in `AgenticWork_Base`, and it stops while `pr.max_open` agent PRs are open (`.agenticwork.json`, 2 by default).
* If the task file names a base branch (for example a Dependabot branch), pass it: `just start-task <id> origin/<branch>`.
* **Private repository without a token (Tier 0):** `main` cannot be fetched in the container, so these recipes exit 3. Ask the human to run `git pull --ff-only` on the host, then use `just pick --offline` and `just start-task --offline <id>`. Never choose `--offline` without that confirmation: it uses `main` as it is.
* Read the full task file, its linked `docs/specs/` file, `docs/architecture.md`, and any referenced ADRs in `docs/adr/`.

### 2. Claim on the Task Branch
**If the task is already published** (its status in the worktree is `completed`, and you were assigned its PR with a reason), don't claim it: run `just reopen <id> "<reason>"` in the worktree and go on as step 7 describes.

Otherwise, in the worktree, mark the task in progress, log the claim, and **commit it right away** so `just active` shows it to everyone:
```bash
taskmd set <id> --status in-progress
taskmd worklog <id> --add "Worker (<cli>) claimed task on branch task/<id>-<slug>"
git add tasks/ && git commit -m "chore(tasks): claim task <id>"
```

### 3. Implement with Craft Discipline
* Follow Superpowers **`test-driven-development`**: write a failing test first, verify it fails for the right reason, write minimal code to pass, then refactor.
* **Set new tests up so that they don't slow the suite down:**
  * One test file per topic, with the shared setup in a helper. If a file grows too big, split it by topic; never merge tests to stay below a limit.
  * Expensive setup (repositories, clones, servers) only for the tests that need it, or made once and copied for each test.
  * No real waiting where the code's time limit can be shortened for the test, for example with a parameter or an environment variable.
* If tests fail unexpectedly or behavior is unclear, invoke Superpowers **`systematic-debugging`** rather than guessing.
* Keep diffs tightly scoped to the task's Acceptance Criteria and `touches:` list.
* Out-of-scope discoveries: `taskmd worklog <id> --add "FOLLOW-UP: <description>"`. The Captain promotes them into tasks on a `plan/<slug>` branch.
* Update `docs/architecture.md` (or add/update an ADR) if the task changed system structure or invariants.

### 4. Verify and Commit
* Run the task's targeted Verification commands (`just verify <id>` when it has a `verify:` block). Don't run the full gate (`just check`, or `just check-template` in `AgenticWork_Base`) right before `just handoff`, which runs it anyway.
* Follow Superpowers **`verification-before-completion`**: do not trust memory or earlier runs—verify fresh output after your final edit.
* Commit all code changes cleanly on the task branch (no stray debug files). `just handoff` refuses while anything outside `tasks/` is uncommitted.

### 5. Hand Off to Reviewer via Herdr
The Reviewer inspects a **separate clone that only sees committed state**, so the handoff metadata must be committed *before* you notify it. One recipe does all of it:
```bash
envelope="$(just handoff <id> <round> "<what you tested, what you did not run>")"
```
`just handoff` runs the gate, removes a stale `approved` tag on rounds 2–3, sets `in-review`, logs `Worker (Round N/3): ...`, commits `tasks/` (worklogs included), and prints the `[HANDOFF:REVIEW]` envelope with the task ID, branch, commit SHA, round, your **absolute working-tree path** (`worktree=`), and the commit the gate passed on (`gate=`). It refuses a round that was already handed off. Change and commit nothing while the gate runs: it stops if `HEAD` or a file outside `tasks/` changed meanwhile, because the result would belong to no commit.

On stderr it also says whether the Reviewer gets a new context. Follow that line; don't decide by the pane's state, because a Reviewer can be shown as `idle` in the middle of a review:
* **`Send /clear to the Reviewer first`** (round 1, no other review open): wait, send `/clear`, wait, then send the envelope.
* **`Do not send /clear`** (rounds 2 and 3, another task under review, a worktree on a Fast Lane `fix/*` branch, or a task file that can't be read): wait, then send only the envelope.

Send both with the `herdr-orchestrate` skill, which shows the commands, to `$REVIEWER_PANE_ID` (falling back to the pane labeled `reviewer` in `herdr pane list`).

**Fast Lane (`fix/*`, no task file):** there is no `just handoff`. Run the gate on the committed, clean tree and name the recipe and the full commit SHA that passed in your message to the Reviewer.

### 6. Respond to Review Feedback
The Reviewer writes its verdict (worklog entry, tag or status) into **your** working tree with `just verdict` and never commits there. Commit it as soon as it arrives:
* **`[REVIEW:CHANGES_REQUESTED]`** (status is back to `in-progress`): run `just record-verdict <id>`, then follow Superpowers **`receiving-code-review`**. Read every blocking item; push back with technical evidence if a critique contradicts the spec or an ADR. Fix valid items via TDD, commit, then `just handoff <id> <next round>` and send the new envelope.
* **`[REVIEW:APPROVED]`**: run `just record-verdict <id> complete`. It makes `status: completed` (tag `approved` kept) the branch's final commit, and refuses without `approved` or with unreviewed changes. Then publish (step 7).
* **`[ESCALATE:BLOCKED]`** (after Round 3): run `just record-verdict <id>` and stop immediately—do not keep iterating without human input.

### 7. Publish and Watch CI
In the task's worktree:
```bash
just publish <id>          # checks main's protection and the gate, pushes, opens a draft PR: [PR:OPENED]
just pr-status <id>        # waits for CI on the pushed commit, up to pr.ci_timeout_minutes (50 by default)
```
`just publish` skips the gate if `just handoff` recorded its pass and only this task's file and worklog changed since; it then runs `just validate-tasks` and names the commit that passed. Otherwise it says why not and runs the gate: after a merge of `main`, any other change, a failed gate run or `just reopen`, and for the first publish of each commit on a `plan/*` or `fix/*` branch.

If the task file names a PR that this one replaces, run `just close-superseded <id> <pr>` after publishing.

| `pr-status` prints | What you do |
| :--- | :--- |
| `[CI:GREEN]` | The PR is now marked ready for review. Report its URL to the Captain or human. If the recipe says that the PR stays a draft (`pr.ready_on_green: false`), report that CI is green and that the human marks it ready; don't do it yourself. With `github.merge_gate: approval` the PR is approved from the human's account before the merge, and any later push voids that approval: push nothing more unless the human asks for it. Then see "Before the next task" below |
| `[CI:RED] failed=<names>` | Read the log excerpt it shows, then `just reopen <id> "<reason, with the run's URL>"` |
| `[PR:CONFLICT]` | `just reopen <id> "conflict with main"` |
| `[CI:TIMEOUT]` | The PR keeps its state. Report it to the human |

It also shows review comments by the repository owner, and only counts those of other accounts. When the human or a host Captain requests changes on the PR, use `just reopen <id> "<summary of the request>"` as well.

`just reopen` removes `approved`, turns the PR back into a draft and prints what comes next:
* **`[TASK:REOPENED] next_round=<N>`**: the task is `in-progress` again. Fix it test-first. For a conflict, run `just sync-main` and then `git merge origin/main` in the worktree. Commit, then continue with step 5 for round `<N>`; after approval, complete, publish and watch CI again. This round counts toward the limit of 3.
* **`[ESCALATE:BLOCKED]`**: Round 3 is used up. The task is `blocked`, and the PR says so. Stop and report to the human.

**Before the next task:** with a Captain, stop and wait for the next assignment. If you pick tasks yourself, you can't clear your own context: suggest in your report that the human sends `/clear` before the next task, and stop there, unless the human asked you to work through several tasks. Never suggest it earlier: review rounds, red CI and `just reopen` need what you remember.

**When `publish` exits 3** the branch is complete but not on GitHub: hand the printed commands to the human. In Tier 0 the human then also watches CI. After a host push for a workflow change, continue with `just pr-status <id>`. With `github.merge_gate: approval`, tell the human that their own approval doesn't count for a branch they pushed themselves: such a PR merges through the admin bypass, once its checks pass.
