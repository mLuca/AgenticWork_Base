---
id: "tpl-048"
title: "just lint-shell also checks *.bats and *.bash files"
status: completed
priority: low
dependencies: []
touches:
  - "justfile"
  - "tests/lint-shell.bats"
  - "tests/agent-github.bats"
  - "tests/herdr-start.bats"
  - "tests/render-guards.bats"
  - "tests/setup-github.bats"
  - "tests/task-workflow.bats"
  - "explainer/index.html"
tags: ["template-maintenance", "tests", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/lint-shell.bats"
completed_at: 2026-12-28
---

# `lint-shell` Covers the Tests

## Reference

* The `FOLLOW-UP:` in `tpl-005`'s worklog
* `docs/adr/0007-template-project-split-and-init.md`: `lint-shell` finds its files with `git ls-files`, so it keeps working when `init-project` deletes `tests/`

## Context & Scope

`just lint-shell` checks `*.sh` and `.githooks/` only. In a bats test, a bare `! grep …` that isn't the last command never fails the test. shellcheck reports that as SC2314, but nobody runs it on the tests.

In scope:
* **`*.bash`** joins the existing shellcheck call with the full rules. `tests/test_helper.bash` and `tests/stub-gh.bash` pass as they are.
* **`*.bats`** gets a call of its own with `--exclude=SC2016,SC2030,SC2031`, and a comment with the reason. Bats runs every `@test` in a subshell, so SC2030 and SC2031 report normal test code, and SC2016 reports literal `$` and backticks in fixtures. Don't exclude these codes for the other files, and don't put them in a `.shellcheckrc`, which would apply to every script.
* **Both calls always run,** so one run shows every finding. The recipe fails if either finds something. A repository without `*.bats` files skips the second call.
* **The remaining findings:** fix them, or disable the code on that line with the reason. The disabled line must keep testing the same thing.
* **`explainer/index.html`:** the node `to` says `shellcheck` runs "on every script and the hook"; add the tests.

Measured with shellcheck 0.11.0 on `43ea0f0`: 190 findings in the `*.bats` files, 185 of them in the three excluded codes. The other five:

| Place | Code |
| :--- | :--- |
| `tests/agent-github.bats:730` and `:731` | SC2089, SC2090 (the quotes are the test data) |
| `tests/render-guards.bats:301` | SC2143 |
| `tests/setup-github.bats:124` | SC2012 |
| `tests/task-workflow.bats:350` | SC2088 (the `~` is expected output) |

Run it again at the start: tests added since then may have new findings. If one is in a file outside `touches`, tell the Captain before changing it.

GitHub's `ubuntu-latest` was Ubuntu 26.04 on 2026-12-28, the container's release, so no older shellcheck needs support. The PR's own CI run confirms it.

Out of scope:
* shellcheck for the scripts inside `justfile` and `template.just` recipes.

## Acceptance Criteria

* [ ] A `*.bats` file with a bare `! grep …` before the last command fails `just lint-shell`.
* [ ] A finding in a `*.bash` file fails it, including one of the three codes that are excluded for `*.bats`.
* [ ] With a finding in a `*.sh` and one in a `*.bats` file, one run reports both.
* [ ] A repository without `tests/` passes, and so does one where a tracked `*.bats` file was deleted but not committed.
* [ ] No test was removed or checks less than before.
* [ ] `just check-template` passes, in the container and in CI.

## Verification

* `bats tests/lint-shell.bats`
* `just check-template`
