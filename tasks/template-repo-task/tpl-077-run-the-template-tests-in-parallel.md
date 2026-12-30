---
id: "tpl-077"
title: "Run the bats files of just check-template in parallel"
status: completed
priority: high
dependencies: ["tpl-065"]
touches:
  - "template.just"
  - "scripts/template/"
  - "tests/"
tags: ["template-maintenance", "workflow", "tests", "approved"]
verify:
  - type: bash
    run: "bats tests/test-template.bats"
completed_at: 2026-12-30
---

# A Faster Template Gate

## Spec Reference

* `docs/adr/0007-template-project-split-and-init.md` (the template's own gate)
* Requested by the human on 2026-12-30: the gate holds the work back.

## Context & Scope

`just test-template` runs `bats tests/`, one test after another. Measured in the dev container (16 cores) on 2026-12-30, with 21 files and 684 tests:

| | Time |
| :--- | :--- |
| Sum of all files | 417 s |
| 8 files at a time | 98 s, all of it `agent-pr.bats` |

The next longest are `agent-flow.bats` with 59 s and `task-workflow.bats` with 44 s.

In scope:
* **`test-template`** runs several files at a time, by default as many as there are cores but at most 8, with a variable to change it. The tools of the image are enough; `bats --jobs` would need GNU parallel, which the image doesn't have.
* **The result stays as strict and readable:** every file runs even if another fails, a failed or crashed file fails the recipe, the output of a failed file is shown whole, and the end shows how many tests ran. A file that runs no test is an error.
* **Split `agent-pr.bats`** by recipe into `agent-pr*.bats`, so that one file no longer sets the total time.
* **Independence:** find and fix what tests share, such as fixed paths in `/tmp`, ports or the Herdr stub. No test is removed, skipped or loosened to make this work.
* **`tests/init-project.bats` in the main checkout:** its setup fails there with `dubious ownership`, because the test's git configuration doesn't trust the folder mounted from the host. It should pass there as well.

Out of scope:
* The gate of derived projects, and `.github/workflows/`: CI calls the same recipe.

## Acceptance Criteria

* [ ] The number of tests is the same as before, or higher because of new ones.
* [ ] Five runs in a row pass in the dev container, and one of them while a second gate runs.
* [ ] A test shows that one failing file, and one that crashes, fail the run without hiding the others.
* [ ] In the dev container `just test-template` takes less than 90 seconds; the worklog has the time before and after. The Worker reports CI's time together with the PR.
* [ ] `just check-template` passes in the main checkout and in a worktree.

## Verification

* `tests/test-template.bats` (new) for the runner itself
* `time just test-template`
* `just check-template`
