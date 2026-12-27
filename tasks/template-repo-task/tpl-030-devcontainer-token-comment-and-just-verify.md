---
id: "tpl-030"
title: "Align the devcontainer.json token comment with ADR-0012 and add just verify with a gate-sized timeout"
status: completed
priority: medium
dependencies: ["tpl-024"]
touches:
  - ".devcontainer/devcontainer.json"
  - "justfile"
  - "AGENTS.md"
  - "tasks/README.md"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/review-task/SKILL.md"
  - ".agents/skills/plan-tasks/SKILL.md"
tags: ["template-maintenance", "agent-prs", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-27
---

# `devcontainer.json` Token Comment and `just verify`

## Spec Reference

* `docs/adr/0012-agent-published-draft-prs.md` Decision 2 (the token lives in `.env`, read only by recipes; `runArgs --env-file` stays commented out) and Alternative 5 (why not `runArgs --env-file`)
* `tasks/template-repo-task/.worklogs/tpl-024.md` (the two promoted follow-ups)

## Context & Scope

Two gaps found while implementing `tpl-024`:

1. **`.devcontainer/devcontainer.json` contradicts ADR-0012.** The comment above the commented-out `runArgs` line still says to uncomment it to pass `GH_TOKEN` into the container. `.env.example`, the README and the explainer now say to leave it commented out, because the recipes read `.env` themselves and no pane may have `GH_TOKEN` in its environment.
2. **`taskmd verify <id>` reports passing tasks as failed.** `taskmd` (0.8.1) stops each `verify:` command after 60 s by default, but `just check-template` takes about 2.5 minutes, so every task whose `verify:` block runs the gate fails at the default and passes with `--timeout 600`. The docs tell Workers and Reviewers to run `taskmd verify <id>` without the flag.

In scope:
* **`devcontainer.json`:** rewrite the comment above `runArgs` so it says the token goes in `.env`, is read only by the recipes (ADR-0012), and the line stays commented out. Keep the line itself commented out. Comment-only change; no image rebuild needed.
* **`justfile`:** a `verify id timeout="600"` recipe that runs `taskmd verify` for that task with `--timeout {{timeout}}` (seconds per command), so a slower derived project can pass a larger value without editing the `justfile`.
* **Docs:** `AGENTS.md` §5, `tasks/README.md`, and the `work-task`, `review-task` and `plan-tasks` skills say `just verify <id>` wherever they now say `taskmd verify <id>`.

Out of scope:
* Shortening existing `verify:` blocks.
* The `taskmd verify` mentions in `tasks/001-configure-project-toolchain.md` (touched by `tpl-029`) and `explainer/index.html` (touched by `tpl-026`); they can switch to `just verify` in a later change.
* Upstream changes to `taskmd`'s default.

## Acceptance Criteria

* [ ] The `devcontainer.json` comment no longer suggests passing `GH_TOKEN` into the container, and `runArgs` stays commented out.
* [ ] `just verify <id>` passes for a task whose `verify:` block runs `just check-template` (for example this one).
* [ ] No changed doc tells an agent to run `taskmd verify <id>` without a timeout that fits the gate.
* [ ] `just check-template` passes.

## Verification

* `just verify tpl-030`
* `grep -rn "taskmd verify" AGENTS.md tasks/README.md .agents/skills` shows no bare `taskmd verify <id>` instruction
* `just check-template`
