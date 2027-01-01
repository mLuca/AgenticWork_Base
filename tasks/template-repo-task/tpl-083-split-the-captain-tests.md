---
id: "tpl-083"
title: "Split tests/captain.bats, so that the template tests take less than 2 minutes again"
status: completed
priority: high
dependencies: ["tpl-077", "tpl-080"]
touches:
  - "tests/"
  - "scripts/template/test-template.sh"
  - "template.just"
tags: ["template-maintenance", "workflow", "tests", "approved"]
verify:
  - type: bash
    run: "bats tests/test-template.bats"
completed_at: 2027-01-01
---

# Split the Captain Tests

## Reference

* Requested by the human on 2027-01-01: the template tests should take less than 2 minutes again.
* `docs/adr/0007-template-project-split-and-init.md` (the template's own gate); `tpl-077`, which did the same with `agent-pr.bats`

## Context & Scope

`scripts/template/test-template.sh` runs several files at a time, but each file is one block. `tests/captain.bats` has grown from 68 to 169 tests since `tpl-077` and now sets the total time. Measured on 2027-01-01:

| | Time |
| :--- | :--- |
| CI, 4 files at a time, before `tpl-080`: `captain.bats`, and with it the whole run | 291 s |
| The same CI run: the other 25 files were done after | 211 s |
| Dev container (16 cores), `captain.bats` split into 7 files, 8 at a time | 135 s |
| The same with `TEST_JOBS=12` | 112 s |

The split was a trial in a throwaway clone. All tests passed. The longest file in it was `check-pr` with 79 to 89 s. The setup costs only about 0.3 s per test, so making it cheaper is not worth it here.

In scope:
* **Split `captain.bats` by command** into `captain*.bats`, for example register, run (start, time limit, stop, status, record), exec and herdr, check-pr, protected files, merge. Cut the conditions of check-pr once more, since they are the longest part.
* **A shared helper** `tests/captain-helper.bash` for the setup and for what more than one file uses, as `agent-pr-helper.bash` does. Helpers that only one file uses stay in that file.
* **`tests/captain.bats` stays** and keeps the tests that compare `captain.sh` with the other scripts: the comments in `scripts/captain.sh` and `scripts/agent-pr.sh` name this file for them.
* **Up to 12 files at a time** by default instead of 8, still never more than there are cores. `TEST_JOBS` stays as it is. The comment in `template.just` names the new number.

Out of scope:
* `scripts/captain.sh`, a protected file, and `scripts/agent-pr.sh`. Nothing in them has to change.
* `.github/` and CI's time (`tpl-084`).
* Any change to what a test checks. No test is removed, skipped, merged with another or loosened.

## Acceptance Criteria

* [x] The sorted list of test names from `captain*.bats` is the same as that of `captain.bats` before. The worklog says how this was compared.
* [x] The bodies of the moved tests are unchanged, apart from what the move itself needs. The worklog names each such change.
* [x] In the dev container, with nothing else running, `just test-template` takes less than 120 s with the default number of files at a time. The worklog has the time before and after, and the longest files.
* [x] Three runs in a row pass, and one more while a second gate runs in another clone.
* [x] The test in `tests/test-template.bats` for the default number of files at a time covers the new limit.
* [x] `scripts/captain.sh` and `scripts/agent-pr.sh` are unchanged.

## Verification

* `just test-template`, with its own output of the time per file
* `git diff --stat` against `main`
