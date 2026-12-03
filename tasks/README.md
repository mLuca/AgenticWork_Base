# Tasks (`driangle/taskmd`)

Each file in this directory represents one atomic, testable task tracked in Git.

## Common Commands

```bash
taskmd list                               # Show all tasks
taskmd status                             # Show currently in-progress tasks
taskmd next                               # Recommend the next unblocked pending task (Captain only, on an up-to-date main)
taskmd next-id                            # Print the next available task ID (Captain only)
taskmd tracks                             # Compute conflict-free parallel tracks (uses dependencies + touches)
taskmd graph --format ascii               # Visualize dependency graph
taskmd set <id> --status <status>         # Transition status: pending | in-progress | in-review | completed | blocked
taskmd worklog <id> --add "<note>"        # Append a timestamped worklog entry (stored in tasks/.worklogs/<id>.md)
taskmd -d <worker-tree>/tasks set ...     # Reviewer: write task state into the Worker's tree from another checkout
taskmd verify <id>                        # Run executable verify checks for a task
taskmd validate                           # Validate frontmatter schema across all tasks
taskmd web start                          # Launch local Kanban/graph UI on http://localhost:8080
```

In `AgenticWork_Base` itself, dispatch with `just next-template` / `just tracks-template` instead: derived-project task `001` stays `pending` there and would always come first.

## Lifecycle Recipes (ADR-0006)

```bash
just active                                              # Read-only: task/* branches and the status committed on each
just handoff <id> <round> ["<note>"]                     # Worker: gate, in-review, worklog, commit tasks/, print [HANDOFF:REVIEW]
WORKER_TREE=<tree> just verdict <id> <approve|changes|block> <round> "<summary>"
                                                         # Reviewer: write the verdict into the Worker's tree (never commits)
just record-verdict <id> [complete]                      # Worker: commit the verdict; `complete` sets completed on approval
just check-task-approvals [base]                         # CI guard: no task becomes completed without the approved tag
```

## Task State & Worklogs

* **`main` holds only `pending` and `completed`.** In-flight state (`in-progress`, `in-review`, `approved`, `blocked`) lives on `task/<id>-<slug>` branches. `just active` reads it from each branch with `git show`, so commit the claim as soon as you set `in-progress`.
* **Nobody commits to local `main`.** Planning and follow-up promotion go on `plan/<slug>` branches and land via PR, so the host's `git pull --ff-only` after each merge never diverges.
* **Only the Captain creates task files and IDs.** Workers record out-of-scope discoveries as `FOLLOW-UP: <description>` worklog entries; when the Captain promotes one, it logs `PROMOTED: <description> -> <new-id>` in the source worklog.
* **The Worker's tree owns task state during review.** The Reviewer writes its verdict there with `just verdict` (`taskmd -d <worker-tree>/tasks ...`) and never commits in it; the Worker commits each handoff and verdict with `just handoff` / `just record-verdict`. Worklog entries live in `tasks/.worklogs/` (untracked until `git add tasks/`), which the recipes stage with the task file.

## Status Lifecycle

`pending` → `in-progress` (Worker claimed on its branch) → `in-review` (`just handoff`: gate passed, handed off) → `in-review` + tag `approved` (Reviewer approved) → `completed` + tag `approved` (`just record-verdict <id> complete`, the branch's final commit). Merging the PR makes it `completed` on `main` at that moment, so dependents stay blocked until then. `changes` verdicts return the task to `in-progress`; the 3-round circuit breaker (or an external blocker) sets `blocked`.

CI rejects any change that sets `completed` without the `approved` tag. Human-gate tasks (tagged `human` before the change, e.g. "build and tag the base image") have no Reviewer and are exempt.

## Fast Lane

A small fix or chore the human requests directly (no spec, no ADR or `docs/architecture.md` impact, no new dependency, one focused diff of roughly under 30 minutes) needs **no task file**: it goes on a `fix/<slug>` branch whose PR references the request. It still needs a failing test first where behavior changes, a fresh passing gate, and one review round; blocking findings move it to the full flow with a task file.
