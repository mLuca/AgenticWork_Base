# Tasks (`driangle/taskmd`)

Each file in this directory represents one atomic, testable task tracked in Git.

## Common Commands

```bash
taskmd list                               # Show all tasks
taskmd status                             # Show currently in-progress tasks
taskmd next                               # Show the next unblocked pending tasks (to take one, use just pick)
taskmd next-id                            # Print the next available task ID (Captain only)
taskmd tracks                             # Compute conflict-free parallel tracks (uses dependencies + touches)
taskmd graph --format ascii               # Visualize dependency graph
taskmd set <id> --status <status>         # Transition status: pending | in-progress | in-review | completed | blocked
taskmd worklog <id> --add "<note>"        # Append a timestamped worklog entry (stored in tasks/.worklogs/<id>.md)
taskmd -d <worker-tree>/tasks set ...     # Reviewer: write task state into the Worker's tree from another checkout
just verify <id> [<seconds>]              # Run a task's verify checks (per command verify.timeout_seconds, default 600; plain taskmd verify fails after 60 s)
taskmd validate                           # Validate frontmatter schema across all tasks
taskmd web start                          # Launch local Kanban/graph UI on http://localhost:8080
```

In `AgenticWork_Base` itself, use `just next-template` / `just tracks-template` instead: derived-project task `001` stays `pending` there and would always come first. `just pick` skips it by itself.

## Lifecycle Recipes (ADR-0006)

```bash
just active                                              # Read-only: task/* branches and the status committed on each
just handoff <id> <round> ["<note>"]                     # Worker: gate, in-review, worklog, commit tasks/, print [HANDOFF:REVIEW]
WORKER_TREE=<tree> just verdict <id> <approve|changes|block> <round> "<summary>"
                                                         # Reviewer: write the verdict into the Worker's tree (never commits)
just record-verdict <id> [complete]                      # Worker: commit the verdict; `complete` sets completed on approval
just reopen <id> "<reason>"                               # Worker: published task back for the next round, or blocked after Round 3
just check-task-approvals [base]                         # CI guard: no task becomes completed without the approved tag
```

## Git and GitHub Recipes (ADR-0012)

```bash
# From the main checkout
just cleanup-merged                      # Remove worktrees and branches of merged PRs (inside the container only)
just pick                                # Sync main and print the next task an agent may take (exit 2: none, with the reason)
just start-task <id> [<base>]            # Sync main, then create or reuse .worktrees/task-<id>
just sync-main                           # Only fetch and fast-forward main

# From the branch's worktree
just publish [<id>]                      # Gate, push, open or refresh the draft PR (no id for plan/* and fix/*)
just pr-status [<id>] [<minutes>]        # Wait for CI (default pr.ci_timeout_minutes); marks the PR ready on green unless pr.ready_on_green is false
just close-superseded <id> <pr>          # Close a PR the task file names as replaced
```

`pick` stops while `pr.max_open` agent PRs are open (2 by default). This and the other defaults above are set in `.agenticwork.json`, which the recipes read from `main` (ADR-0014).

Exit codes: 0 success, 1 error, 2 nothing to do or waiting for the human, 3 the human must run the printed commands on the host. Exit 3 is normal without a GitHub token (Tier 0, see `.env.example`) and for every write while `github.tier` is below 2. In a private repository without a token, the human runs `git pull --ff-only` on the host and the agents add `--offline` to `pick` and `start-task`.

## Task State & Worklogs

* **`main` holds only `pending` and `completed`.** In-flight state (`in-progress`, `in-review`, `approved`, `blocked`) lives on `task/<id>-<slug>` branches. `just active` reads it from each branch with `git show`, so commit the claim as soon as you set `in-progress`.
* **Nobody commits to local `main`.** Planning and follow-up promotion go on `plan/<slug>` branches and land via PR, so `just sync-main` (or the host's `git pull --ff-only`) can always fast-forward.
* **Only the Captain creates task files and IDs.** That is the dispatcher: the human, a captain pane, or a host Captain (an assistant on the host in Captain mode, ADR-0015) during its run. Workers record out-of-scope discoveries as `FOLLOW-UP: <description>` worklog entries; when the Captain promotes one, it logs `PROMOTED: <description> -> <new-id>` in the source worklog.
* **Every Worker has its own worktree** (`.worktrees/task-<id>`, from `just start-task`), also when it works alone. **That tree owns task state during review.** The Reviewer writes its verdict there with `just verdict` (`taskmd -d <worker-tree>/tasks ...`) and never commits in it; the Worker commits each handoff and verdict with `just handoff` / `just record-verdict`. Worklog entries live in `tasks/.worklogs/` (untracked until `git add tasks/`), which the recipes stage with the task file.

## Status Lifecycle

`pending` → `in-progress` (Worker claimed on its branch) → `in-review` (`just handoff`: gate passed, handed off) → `in-review` + tag `approved` (Reviewer approved) → `completed` + tag `approved` (`just record-verdict <id> complete`, the branch's final commit) → `just publish` and `just pr-status` (draft PR, ready on green CI). Then the human merges, or a host Captain with `scripts/captain.sh merge` (ADR-0015). Agents in the container never approve or merge. With `github.merge_gate: approval` (ADR-0013, ADR-0014) GitHub also requires an approval from the human's account first. Merging the PR makes it `completed` on `main` at that moment, so dependents stay blocked until then. `changes` verdicts return the task to `in-progress`, and so does `just reopen` after red CI, a conflict or a change request on the PR; the 3-round circuit breaker (or an external blocker) sets `blocked`.

CI rejects any change that sets `completed` without the `approved` tag. Human-gate tasks (tagged `human` before the change, e.g. "build and tag the base image") have no Reviewer and are exempt. Only the human merges their completion, in Captain mode as well.

## Fast Lane

A small fix or chore the human requests directly (no spec, no ADR or `docs/architecture.md` impact, no new dependency, one focused diff of roughly under 30 minutes) needs **no task file**: it goes on a `fix/<slug>` branch in its own worktree, published with `just publish`. Its first commit subject names the request, because it becomes the PR title. It still needs a failing test first where behavior changes, a fresh passing gate, and one review round; blocking findings move it to the full flow with a task file.
