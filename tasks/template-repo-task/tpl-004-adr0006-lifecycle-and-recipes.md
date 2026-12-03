---
id: "tpl-004"
title: "Implement ADR-0006 task-state lifecycle, handoff/verdict recipes, and CI approved-tag guard"
status: completed
priority: high
dependencies: ["tpl-003"]
touches:
  - "justfile"
  - "scripts/task-workflow.sh"
  - ".github/workflows/ci.yml"
  - ".agents/skills/"
  - "AGENTS.md"
  - "tasks/README.md"
tags: ["template-maintenance", "adr-0006", "workflow", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-03
---

# Implement ADR-0006 Task-State Lifecycle, Deterministic Recipes, and CI Guard

## Reference

* `docs/adr/0006-task-state-and-merge-completion.md`
* `docs/reviews/2026-12-02-template-review.md` (Concept #2, #3, #5; Structure #2; Bugs #2, #6, #7)

## Context & Scope

In scope:
* Add deterministic workflow recipes to `justfile`:
  * `just active` — read-only view listing `task/*` branches and each branch's task status via `git show`.
  * `just handoff <id> <round>` — Worker helper that sets `in-review`, logs the handoff, commits `tasks/`, and prints the structured `[HANDOFF:REVIEW]` envelope with `commit=` and `worktree=`.
  * `just verdict <id> <approve|changes|block> <round> <summary>` — Reviewer helper that **only writes** task state (`taskmd -d "$WORKER_TREE/tasks"`) and prints the verdict envelope (**never runs `git commit`** in the Worker's tree).
  * `just record-verdict <id> [complete]` — Worker helper that commits `tasks/` after a verdict arrives (and sets `status: completed` while preserving tag `approved` when `complete` is passed on `[REVIEW:APPROVED]`).
* Add a CI check in `.github/workflows/ci.yml` that fails any PR setting a task file to `status: completed` without the `approved` tag.
* Update `.agents/skills/work-task/SKILL.md`, `.agents/skills/review-task/SKILL.md`, `.agents/skills/plan-tasks/SKILL.md`, `.agents/skills/herdr-orchestrate/SKILL.md`, `AGENTS.md`, and `tasks/README.md` to match ADR-0006:
  * Never commit directly to local `main` (`plan/<slug>` PRs for planning and follow-up promotion).
  * Single dispatcher assigns explicit task IDs; Workers log `FOLLOW-UP:` entries and Captain marks promoted ones (`PROMOTED: ... -> <id>`).
  * Host `git pull --ff-only` after merge + `work-task` `main`-freshness check before branching.
  * Worker commits `status: completed` as the branch's final commit on `[REVIEW:APPROVED]`.
  * Add a lightweight **Fast Lane** section for small standalone fixes (< 30 min) and note in `AGENTS.md` that inside `AgenticWork_Base` itself the gate is `just check-template` and dispatch uses `just next-template` / `just tracks-template` (never plain `taskmd next`, which would recommend derived-project task `001`).

Out of scope:
* Multi-pair launcher (`just herdr-pair`) — planned after these foundation tasks land.

## Acceptance Criteria

- [ ] `just active`, `just handoff`, `just verdict` (no git commit), and `just record-verdict` are implemented and pass `shellcheck` / `just --list`.
- [ ] `.github/workflows/ci.yml` fails a PR that marks a task `completed` without the `approved` tag and passes when `approved` is present.
- [ ] All four workflow skills, `AGENTS.md`, and `tasks/README.md` consistently document the ADR-0006 lifecycle, Fast Lane, and `AgenticWork_Base`'s `just check-template` gate and `just next-template` / `just tracks-template` dispatch.

## Verification

```bash
just check-template
```
