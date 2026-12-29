---
id: "tpl-051"
title: "The Reviewer starts each task with a fresh context"
status: completed
priority: medium
dependencies: []
touches:
  - "scripts/task-workflow.sh"
  - "tests/task-workflow.bats"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - ".agents/skills/review-task/SKILL.md"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "herdr", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-29
---

# Fresh Context for the Reviewer

## Reference

* `AGENTS.md` §3: "Reviewer operates in a fresh context"
* `tasks/template-repo-task/tpl-047-herdr-start-check-order-and-no-local.md` also changes `review-task`

## Context & Scope

The docs promise a fresh context per task, but the `reviewer` pane is one long session and nothing resets it. It keeps the transcripts and assumptions of earlier tasks.

**Tested** on a separate Herdr 0.9.5 server with Claude Code 2.1.358, Codex 0.172.0 and agy 1.6.4: `herdr agent prompt <pane> "/clear"` resets the context in all three. The agent was told a codeword; after `/clear` it no longer knew it, without `/clear` it did. So one command works for every CLI.

In scope:
* **The Worker resets the Reviewer before round 1.** It sends `/clear` to the Reviewer's pane, waits with `herdr agent wait`, then sends the handoff. Rounds 2 and 3 keep the context.
* **Never during another review.** Several Workers share one Reviewer, and Herdr shows it as `idle` while its gate runs in the background. Waiting for `idle` is therefore not enough: a `/clear` could wipe a review that is under way. `just handoff` decides instead, from the task files in the working trees of all `task/*` branches: a review is open if another task is `in-review` without the tag `approved`. A verdict changes that file at once, before the Worker commits it.
* **`just handoff`** says on stderr whether to send `/clear` first: yes in round 1 if no other review is open, otherwise no, with the reason. The envelope on stdout stays as it is. If a task file can't be read, the answer is no.
* If two Workers hand off at the same moment, both may see the other's review and skip the reset. That's fine: the only harm is an older context.
* **The skills:** `work-task` and `herdr-orchestrate` show the step, and `review-task` says that everything it needs is in the handoff, the task file and the worklog, because the context may be new. `README.md` and `explainer/index.html` mention it where they describe the Reviewer.

Out of scope:
* Resetting the Workers.
* Sending anything to Herdr from `just handoff`: it stays usable without Herdr.
* Restarting the Reviewer's CLI.

## Acceptance Criteria

* [ ] Round 1 without another open review: `just handoff` says to send `/clear` first.
* [ ] Round 1 while another task is `in-review` without `approved`: it says not to, and names that task. This also holds if only the other working tree's file says so.
* [ ] A task with a verdict (tag `approved`, or back to `in-progress`, or `blocked`) doesn't count as an open review, also while the verdict is uncommitted.
* [ ] Rounds 2 and 3 never ask for a reset.
* [ ] stdout holds only the envelope, unchanged.
* [ ] Both skills show the order: wait, `/clear`, wait, handoff.
* [ ] `just check-template` passes.

## Verification

* `bats tests/task-workflow.bats`
* `just check-template`
