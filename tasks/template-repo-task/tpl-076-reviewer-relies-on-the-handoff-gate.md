---
id: "tpl-076"
title: "Reviewer and just publish rely on the gate that just handoff ran, instead of repeating it"
status: completed
priority: high
dependencies: ["tpl-065"]
touches:
  - "scripts/task-workflow.sh"
  - "scripts/agent-pr.sh"
  - "scripts/agent-gate.sh"
  - "justfile"
  - "tests/task-workflow.bats"
  - "tests/agent-pr-gate.bats"
  - "tests/agent-pr-helper.bash"
  - ".agents/skills/review-task/SKILL.md"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/plan-tasks/SKILL.md"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - "AGENTS.md"
  - "docs/specs/0001-agent-published-prs.md"
  - "README.md"
  - "explainer/index.html"
  - "tasks/template-repo-task/"
tags: ["template-maintenance", "workflow", "agent-prs", "approved"]
verify:
  - type: bash
    run: "bats tests/task-workflow.bats tests/agent-pr*.bats"
completed_at: 2026-12-30
---

# One Gate Run per Handoff

## Spec Reference

* Requested by the human on 2026-12-30: the Worker's run is enforced, and the Reviewer relies on it. If the review changes nothing, `just publish` doesn't repeat it either.
* `docs/adr/0006-task-state-and-merge-completion.md`, `docs/adr/0012-agent-published-draft-prs.md`

## Context & Scope

`just handoff` runs the gate and refuses if it fails, so the Worker's run is enforced already. The Reviewer then runs the same gate on the same code, and often once more through `just verify`, because most `verify:` blocks list the gate as well. After the approval, `just publish` runs it again, although only the task's state has changed.

In scope:
* **`just handoff`** states in the envelope which commit passed which gate, for example `gate=check-template passed at <sha>`, instead of asking the Reviewer to verify it. The worklog entry stays the record. Both name the full commit SHA. For `just publish` it also records the commit and the gate in the worktree's git directory (`git rev-parse --git-path`), after a pass and never otherwise. Every recipe that runs the gate deletes an existing record first, and so does `just reopen`, so an old pass can't outlive a failed run or a red CI.
* **`just publish <id>`** skips the gate if that record names the same gate and an ancestor of HEAD, with no merge commit in between, from which HEAD differs only in this task's own file and its worklog. Without an ID (`plan/*`, `fix/*`) the record must name HEAD itself. It then runs `just validate-tasks` and says which commit passed. In every other case it runs the gate as today and records the pass, so repeating a `publish` that failed later doesn't repeat the gate: no record, a merge of `main`, a changed file, another gate.
* **`review-task`:** the Reviewer doesn't repeat the gate. It checks that the worklog has the entry of this round, and that nothing outside `tasks/` changed between the commit that passed and the one under review. Running single tests to check a finding is always fine. It runs the gate itself in its clone only if:
  * one of the two checks fails, or it has a concrete doubt;
  * the project's CI doesn't run the gate as a required check, or `github.tier` is below 2 or there is no token. Then `just publish` stops before its own gate, and no other independent run is left.
* **Tests that CI skips:** if the change touches what only the container can test (in the template: the real Herdr, Codex' guards and the git identity), the Reviewer runs those test files in its clone.
* **`just verify` in the review:** only the commands that the gate doesn't cover.
* **`plan-tasks`:** a `verify:` block no longer lists the gate, because `just handoff` runs it. Remove it from the blocks of the pending `tpl-*` tasks. Completed tasks and `tasks/001`, whose subject is the gate itself, stay as they are.
* **`work-task`:** no extra full gate right before `just handoff`, which runs it anyway, and no more mention of the Reviewer's gate in the background.
* **Fast Lane:** without a task there is no handoff recipe. The Worker names the commit that passed in its message, and `just publish`, without a record of that commit, runs the gate before anything is pushed. The same goes for `plan/*`.
* **Spec 0001 §4.3** says that `publish` repeats the handoff gate for task branches. Amend that sentence and the status line, with the human's decision as the reason.
* `AGENTS.md`, `README.md` and the explainer, where they say that the Reviewer runs the gate.

What stays: the gate in `just handoff`, in `just publish` for everything that has no recorded pass, and CI as the independent run in a clean clone before every merge. The record only saves time and is no proof against an agent that forges it; CI is. A file that is missing from the commit, because it is ignored or only exists in the Worker's tree, now shows up in CI and no longer in the review; the docs say so.

Out of scope:
* Spec 0004: PRs that a Captain writes have no handoff, so the Reviewer still runs their gate.

## Acceptance Criteria

* [ ] The envelope names the gate and the commit that passed. A test compares that commit with the one the gate ran on.
* [ ] No handoff envelope is printed when the gate fails (existing behavior, covered by a test).
* [ ] After a clean review, `just publish <id>` runs `validate-tasks` but not the gate. One test each shows that it runs the gate without a record, after a failed gate that followed a pass on the same commit, after `just reopen`, after a change to a file outside `tasks/`, to another task, after a merge of `main` (an empty one as well), and for the first `publish` of `plan/*` and `fix/*` branches.
* [ ] A second `just publish` of the same commit, after a failed push or PR call, doesn't repeat the gate, on every kind of branch.
* [ ] `review-task` names both checks and every case in which the Reviewer runs the gate itself.
* [ ] No `verify:` block of a pending `tpl-*` task lists the gate, and `plan-tasks` says why.
* [ ] `just check-template` passes.

## Verification

* `bats tests/task-workflow.bats tests/agent-pr*.bats`
* `grep -nE 'just check(-template)?' .agents/skills/review-task/SKILL.md` shows the gate only for the exceptions.
