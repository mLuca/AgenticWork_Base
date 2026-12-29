---
id: "tpl-045"
title: "Human gate: live run with two Workers and one Reviewer"
status: completed
priority: low
dependencies: ["tpl-044"]
touches: []
tags: ["template-maintenance", "herdr", "human"]
verify:
  - type: assert
    check: "after just herdr-start and just herdr-add-worker, a handoff from worker-2 is answered in worker-2's pane while the first Worker also has a task in flight"
completed_at: 2026-12-28
---

# Human Gate: Two Workers, One Reviewer

## Reference

* `tasks/template-repo-task/tpl-044-herdr-add-worker-recipe.md`
* `.agents/skills/herdr-orchestrate/SKILL.md` ("Captain Loop", "Panes for Several Workers")

## Context & Scope

In the container, after `tpl-044` merges. Use the next two real tasks that `just pick` allows side by side, so this costs nothing extra.
1. Close an old workspace if there is one, then `just herdr-start`.
2. `just herdr-add-worker`, from a plain terminal instead of the monitor pane.
3. Assign one task to each Worker and let both go through a review round.

## Acceptance Criteria

* [x] `worker-2` starts below `worker`, and its environment has its own `WORKER_PANE_ID`.
* [x] The Reviewer answers each handoff in the pane that sent it, without an extra instruction in its prompt.
* [x] After `just herdr-stop` and a restart that restores the workspace, `just herdr-add-worker` refuses and says what to do. Not met in the first run; met after `tpl-050`, see the worklog.
* [x] The result, including which CLIs ran, is in this task's worklog; anything that went wrong is a `FOLLOW-UP:`.
