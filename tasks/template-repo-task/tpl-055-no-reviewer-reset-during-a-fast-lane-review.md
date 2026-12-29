---
id: "tpl-055"
title: "just handoff doesn't reset the Reviewer while a Fast Lane branch is open"
status: completed
priority: low
dependencies: ["tpl-051"]
touches:
  - "scripts/task-workflow.sh"
  - "tests/task-workflow.bats"
  - ".agents/skills/work-task/SKILL.md"
tags: ["template-maintenance", "herdr", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-29
---

# No Reviewer Reset During a Fast Lane Review

## Reference

* `tasks/template-repo-task/tpl-051-fresh-reviewer-context.md` added the advice about `/clear`
* `AGENTS.md` §3, Fast Lane: one review round, by the Reviewer pane or the human

## Context & Scope

In round 1, `just handoff` says whether the Worker should send `/clear` to the Reviewer first. `open_review` in `scripts/task-workflow.sh` decides that from the task files of the other `task/*` worktrees.

A Fast Lane fix has no task file, so its review is invisible: with a worktree on `fix/x`, `just handoff` still says to send `/clear` (tested on tpl-051's last commit). If the Reviewer's gate for that fix runs in the background, Herdr shows the pane as `idle`, and the `/clear` wipes the review.

In scope:
* **A worktree on a `fix/*` branch counts as an open review.** `just handoff` then says not to send `/clear` and names the branch and its worktree.
* **`work-task`** lists this reason next to the others.

Nothing records whether such a review has started or ended, so the answer stays no until `just cleanup-merged` removes the worktree. That's fine: the only harm is an older context.

Out of scope:
* Recording the state of Fast Lane reviews.
* Waiting for a sign of the new session after `/clear` (the `FOLLOW-UP:` in `tpl-051`'s worklog): nine of nine messages arrived without it. Plan it only if a handoff gets lost.
* `plan/*` branches: the human reviews them.
* `README.md` and `explainer/index.html`: they say "unless another review is open", which stays true.

## Acceptance Criteria

* [ ] Round 1 with a worktree on a `fix/*` branch: `just handoff` says not to send `/clear`, and names the branch and the worktree.
* [ ] A `fix/*` branch without a worktree, and a worktree on a `plan/*` branch, don't prevent the reset.
* [ ] stdout holds only the envelope, unchanged.
* [ ] `work-task` names the reason.
* [ ] `just check-template` passes.

## Verification

* `bats tests/task-workflow.bats`
* `just check-template`
