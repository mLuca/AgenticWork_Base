---
id: "tpl-084"
title: "Run the template tests in three CI jobs at a time"
status: completed
priority: medium
dependencies: ["tpl-083"]
touches:
  - ".github/workflows/template-ci.yml"
  - "scripts/template/test-template.sh"
  - "tests/test-template.bats"
  - "template.just"
  - "explainer/index.html"
tags: ["template-maintenance", "workflow", "tests", "ci", "approved"]
completed_at: 2027-01-02
---

# A Faster Template CI

## Reference

* Requested by the human on 2027-01-01, together with `tpl-083`
* `docs/adr/0007-template-project-split-and-init.md`, `.github/rulesets/template-main.json`

## Context & Scope

CI runs 4 test files at a time. All files together took about 880 s there on 2027-01-01, so even a perfect split needs about 220 s in one job. In three jobs it is about 75 s each, plus the installation of the tools.

In scope:
* **`test-template.sh` can run a part of the files:** with `TEST_SHARD=<k>/<n>`, for example `2/3`. The same rule gives every file to exactly one part, and spreads the long ones. Without the variable everything runs, as today. An empty or invalid value and a part without files are errors. The output names the part, and the comment in `template.just` the variable. `tests/test-template.bats` unsets it in its setup, because CI sets it for the tests as well.
* **`template-ci.yml`:** the tests run as a matrix of three jobs, with `fail-fast: false`, so one failed part doesn't hide the others. The job has no `if:` and no `continue-on-error`: with them, a part that was skipped or failed could count as a success.
* **The quick checks** of today's job (hadolint, pins, version bump) run in a job of their own, next to the tests.
* **The required check keeps its name,** `Base Image Pin & Version Checks`, so no ruleset changes. It becomes a small job that only waits for the others, and passes only if the test jobs and the quick checks have passed. **GitHub counts a skipped required job as passed,** and a job is skipped if one that it needs fails. So it needs `if: always()` and an explicit comparison of each needed result with `success`; a skipped or cancelled one fails it.
* **`explainer/index.html`,** only where it describes this workflow's job.

Out of scope:
* `ci.yml`, the rulesets, and derived projects, which don't have this workflow.
* A time limit that fails CI: the runners' speed varies.

The agents' token can't push a change to a workflow file. So `just publish` exits 3 after the Reviewer's approval, and the human pushes the branch and merges the PR. What only GitHub can show is therefore checked after that push, and not by the Worker or the Reviewer.

## Acceptance Criteria

Before the approval, by the Worker and the Reviewer:

* [x] For 1 to 5 parts, each test file is in exactly one part, including with files tagged `slow`. A test checks this on `tests/` itself.
* [x] Tests cover an invalid `TEST_SHARD` (`0/3`, `4/3`, `1/0`, `x`, empty) and a part without files.
* [x] A test reads `template-ci.yml` and fails if the matrix and `<n>` don't match, if the required job lacks `always()`, one of the jobs it has to wait for, or the comparison with `success`, or if the test job has an `if:` or `continue-on-error`.

After the push and before the merge, by the human or an assistant on the host. These don't block the Reviewer's approval:

* [ ] On the PR, the three test jobs together ran as many tests as `just test-template` does.
* [ ] On the PR, Template CI takes less than 2:30 from start to end. A comment on the PR has the time before and after.
* [ ] Shown once on GitHub, on a branch that isn't merged: with one failing test the required check is red, not skipped. The human pushes that commit, because of the workflow file.

## Verification

* `bats tests/test-template.bats`, for the Worker while it works; the gate covers it
* The checks of the PR on GitHub, and of the commit with the failing test
