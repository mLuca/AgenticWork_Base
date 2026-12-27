---
id: "tpl-029"
title: "Task 001 adds the project-checks job to the main ruleset; ADR-0012's spec link holds in derived projects"
status: completed
priority: medium
dependencies: ["tpl-022"]
touches:
  - "tasks/001-configure-project-toolchain.md"
  - "docs/adr/0012-agent-published-draft-prs.md"
tags: ["template-maintenance", "agent-prs", "github", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "grep -q 'integration_id' tasks/001-configure-project-toolchain.md && grep -q 'setup-github' tasks/001-configure-project-toolchain.md"
  - type: bash
    run: "grep -q 'init-project' docs/adr/0012-agent-published-draft-prs.md"
completed_at: 2026-12-27
---

# Task 001 Requires `project-checks` in the Ruleset; ADR-0012's Spec Link

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.2, §4.9
* `docs/adr/0012-agent-published-draft-prs.md` Decision 3
* `tasks/template-repo-task/.worklogs/tpl-022.md` (the two promoted follow-ups)

## Context & Scope

Two gaps found while implementing `tpl-022`:

1. **A derived project can merge with a red `just check`.** Task `001` tells the project to enable the `project-checks` job in `.github/workflows/ci.yml`, but `.github/rulesets/main.json` requires only `Workflow & Tooling Checks` and `Completed tasks carry the approved tag`. The template's `main.json` can't require `project-checks` itself: in the template the job is commented out, so no PR could ever merge.
2. **ADR-0012 points to a deleted spec in derived projects.** `just init-project` deletes `docs/specs/0001-agent-published-prs.md`, but ADR-0012, which derived projects keep, names it on its `Related Spec:` line (line 5, its only reference to spec 0001).

In scope:
* **`tasks/001-configure-project-toolchain.md`:** next to the `project-checks` step, tell the project to add the enabled job's `name:` (default `Project Verification Gate (just check)`) to `required_status_checks` in `.github/rulesets/main.json` as `{ "context": "<name>", "integration_id": 15368 }`, then rerun `just setup-github` on the host (it updates the existing `PRs for main` ruleset). Skip this on Tier 0 (no rulesets). Add a matching Acceptance Criteria checkbox.
* **ADR-0012 line 5 only:** append to the `Related Spec:` value a note that the spec exists only in the template repository and `just init-project` removes it in derived projects. Nothing else in the accepted ADR changes (append-only convention).

Out of scope:
* Changing the template's `.github/rulesets/main.json` or `ci.yml`.
* The rest of the docs and skills: `tpl-024`.

## Acceptance Criteria

* [ ] Task `001` names the exact ruleset entry (job name, `integration_id` 15368), the file, and the `just setup-github` rerun, with an Acceptance Criteria checkbox for it.
* [ ] ADR-0012's `Related Spec:` line says the spec is template-only and removed by `just init-project`; no other line of the ADR changes.
* [ ] `just check-template` passes.

## Verification

* `git diff main -- docs/adr/0012-agent-published-draft-prs.md` changes only line 5.
* `just check-template`
