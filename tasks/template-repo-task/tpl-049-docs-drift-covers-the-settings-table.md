---
id: "tpl-049"
title: "just check-docs-drift compares README's settings table with the reader"
status: completed
priority: low
dependencies: ["tpl-038", "tpl-042"]
touches:
  - "template.just"
  - "tests/docs-drift.bats"
  - "README.md"
tags: ["template-maintenance", "project-config", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/docs-drift.bats"
completed_at: 2026-12-28
---

# Docs Drift Check for the Settings Table

## Reference

* The `FOLLOW-UP:` in `tpl-038`'s worklog
* `docs/specs/0003-project-configuration.md` §4.1 and `docs/adr/0014-project-configuration.md`

## Context & Scope

`README.md` has a table of the `.agenticwork.json` keys under "Project Settings". `scripts/agent-config.sh` holds the real keys, ranges and defaults. Nothing compares the two, so the table can go out of date unnoticed, for example when the `github.*` keys of spec 0003 are added.

In scope:
* **`just check-docs-drift` compares both:** every key of the reader has exactly one row and every row has a key. The default matches, and so do the range of an integer (`1 to 5`, or one value if both ends are equal) and the list of CLIs for `agents.*`. The cell "the same" stands for the values of the row above.
* **Values of the other types aren't compared,** because the table describes them in words (`pr.gate_paths`, `pr.ready_on_green`).
* **The expected values come from the reader.** Load `scripts/agent-config.sh` as a library and query `rules` in its `_AGC_JQ`. Don't write a second list of keys, and don't change the reader. This was tried while planning: the 8 rows of `tpl-038` match.
* **A missing or empty table is an error,** so a renamed heading can't turn the check off. The message names the key, both values and the file to change, like the other messages of this recipe.
* **`README.md`:** the sentence that lists what `just check-docs-drift` covers also names the settings table.

Out of scope:
* The defaults that `explainer/index.html`, `AGENTS.md`, the skills and `tasks/` mention in their text.
* `docs/specs/0003`: it describes the design, including keys that don't exist yet.

## Acceptance Criteria

* [ ] One test per difference: a key without a row, a row without a key, a key with two rows, another default, another integer range, another list of CLIs.
* [ ] A README without the section, or with an empty table, fails.
* [ ] A key added only to a copy of the reader fails the check, without a change to the recipe.
* [ ] The real `README.md` passes, and the existing tests in `tests/docs-drift.bats` still check what they did before.
* [ ] `just check-template` passes.

## Verification

* `bats tests/docs-drift.bats`
* `just check-template`
