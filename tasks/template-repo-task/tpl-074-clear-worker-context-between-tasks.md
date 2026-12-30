---
id: "tpl-074"
title: "Give a Worker a fresh context before each new task"
status: completed
priority: medium
dependencies: []
touches:
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - ".agents/skills/work-task/SKILL.md"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "workflow", "docs", "approved"]
completed_at: 2026-12-30
---

# A Fresh Context for Each Worker Task

## Spec Reference

* `docs/adr/0006-task-state-and-merge-completion.md` (task state lives in the task file, the worklog and the branch)
* Requested by the human on 2026-12-29: growing contexts could confuse implementation and review.

## Context & Scope

The Reviewer gets `/clear` before round 1 of each task. Workers never do, so a Worker carries old file contents and decisions from one task into the next.

In scope, as instructions in the skills:
* **`herdr-orchestrate`, Captain loop:** before a Worker gets a new task, send it `/clear`, wait until it is idle, then send the task. Only if its previous PR reached `[CI:GREEN]`, or is merged or closed, the pane is `idle` or `done`, and nothing it started is still running there. Never within a task: review rounds, a red CI and `just reopen` need what the Worker remembers.
* **The prompt after `/clear` stands on its own:** the task ID, `AGENTS.md` and the `work-task` skill, the Reviewer's pane, and that the Worker starts from the main checkout. After `/clear` a CLI can still be in the folder of its last worktree, which `just cleanup-merged` may have removed.
* **`work-task`:** a standalone Worker that picks for itself can't clear itself. When it reports `[CI:GREEN]`, it suggests that the human sends `/clear` before the next task.
* **When to restart the workspace instead:** after a rebuilt container, updated CLIs, or changed agent settings or guards, and when a pane stays stuck.
* The passage in `README.md` on the Reviewer's fresh context names the Workers as well.

Out of scope:
* A recipe that sends `/clear` by itself, and the Reviewer's rules.

## Acceptance Criteria

* [ ] Both skills say when a Worker is cleared, and when never.
* [ ] The order in the Captain loop is: previous PR green or merged, `cleanup-merged`, `pick`, `/clear`, wait, assign.
* [ ] `just check-template` passes.

## Verification

* Read both skills once as a Captain and once as a Worker.
* `just check-template`
