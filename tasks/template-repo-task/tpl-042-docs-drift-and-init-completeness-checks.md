---
id: "tpl-042"
title: "Gate checks for stale ADR statuses, the ADR index and leftovers of init-project"
status: completed
priority: medium
dependencies: []
touches:
  - "template.just"
  - "tests/docs-drift.bats"
  - "tests/init-project.bats"
  - "README.md"
tags: ["template-maintenance", "release", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/docs-drift.bats tests/init-project.bats"
completed_at: 2026-12-28
---

# Docs Drift and `init-project` Completeness

## Reference

* `docs/adr/0006-task-state-and-merge-completion.md`, `docs/adr/0007-template-project-split-and-init.md`
* Found by hand while preparing `v1.0.0`: ADR-0009 to 0011 were still "Proposed" long after their tasks were completed, the README's ADR range ended at `ADR-0012`, and `init-project` would have left two template specs in new projects.

## Context & Scope

In scope:
* **`check-docs-drift`** in `template.just`, part of `check-template`, written like `check-explainer-drift`:
  * Every `docs/adr/NNNN-*.md` except `0000-template.md` is in the index of `docs/adr/README.md` exactly once, and every index entry has a file.
  * The status keyword (`Proposed`, `Accepted`, `Deprecated`, `Superseded`) is the same in both. The notes in parentheses may differ.
  * An ADR that is `Proposed` fails if its status line names a `tpl-*` task that is no longer `pending`, or a spec that is `Approved` or `Implemented`. Not only `completed`: that status is set after the approval, so the check would fail at `just publish` instead of at `just handoff`.
  * The ADR range in `README.md` ends at the newest ADR.
* **CI:** `template-ci.yml` doesn't run `check-template`, and agents can't push workflow changes. So `tests/docs-drift.bats` also runs the recipe on the real repository, like the last test in `tests/explainer-drift.bats`.
* **`tests/init-project.bats`** checks the initialized project instead of the delete list. None of these are left: numbered specs other than `0000-template.md`, `template-*` files in `.github/rulesets/` and `.github/workflows/`, `tpl-*` task files, `scripts/template/`.
* **`README.md`:** name the new check where the template gate is described.

Out of scope:
* Changing accepted ADRs beyond their status line.

## Acceptance Criteria

* [ ] One failing example per rule above, with a message that names the file and what to change.
* [ ] A new `docs/specs/0099-x.md` or `.github/rulesets/template-x.json` in the template that `init-project` doesn't delete fails the suite.
* [ ] The real repository passes, also through `just test-template` alone.
* [ ] `just check-template` passes.

## Verification

* `bats tests/docs-drift.bats tests/init-project.bats`
* `just check-template`
