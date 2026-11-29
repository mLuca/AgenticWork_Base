# Tasks (`driangle/taskmd`)

Each file in this directory represents one atomic, testable task tracked in Git.

## Common Commands

```bash
taskmd list                               # Show all tasks
taskmd status                             # Show currently in-progress tasks
taskmd next                               # Recommend the next unblocked pending task
taskmd next-id                            # Print the next available task ID
taskmd tracks                             # Compute conflict-free parallel tracks (uses dependencies + touches)
taskmd graph --format ascii               # Visualize dependency graph
taskmd set <id> --status <status>         # Transition status: pending | in-progress | in-review | completed | blocked
taskmd worklog <id> --add "<note>"        # Append a timestamped worklog entry (stored in tasks/.worklogs/<id>.md)
taskmd -d <worker-tree>/tasks set ...     # Reviewer: write task state into the Worker's tree from another checkout
taskmd verify <id>                        # Run executable verify checks for a task
taskmd validate                           # Validate frontmatter schema across all tasks
taskmd web start                          # Launch local Kanban/graph UI on http://localhost:8080
```

## Task State & Worklogs

Task status, tags, and worklogs are owned by the **Worker's working tree**. The Reviewer works from a separate clone and writes verdicts into the Worker's tree with `taskmd -d <worker-tree>/tasks ...`; the Worker commits `tasks/` right after each handoff and each verdict. Worklog entries live in `tasks/.worklogs/` (untracked until `git add tasks/`), so always commit the whole directory, not just the task file.

## Status Lifecycle

`pending` → `in-progress` (Worker claimed) → `in-review` (Worker passed `just check` & handed off) → `in-review` + tag `approved` (Reviewer approved, awaiting human merge) → `completed` (marked after human merges to `main`), or `blocked` (3-round circuit breaker tripped or external blocker).
