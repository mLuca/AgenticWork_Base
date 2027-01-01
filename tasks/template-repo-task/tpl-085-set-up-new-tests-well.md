---
id: "tpl-085"
title: "Set up new tests well from the start, and stop a test file before it grows too big"
status: completed
priority: medium
dependencies: ["tpl-083"]
touches:
  - ".agents/skills/plan-tasks/SKILL.md"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/review-task/SKILL.md"
  - "scripts/template/test-template.sh"
  - "tests/test-template.bats"
tags: ["template-maintenance", "workflow", "tests", "approved"]
completed_at: 2027-01-01
---

# New Tests That Don't Slow the Suite Down

## Reference

* Requested by the human on 2027-01-01: new tests should be set up in a performant way from the start, and not slow the suite down unnecessarily.
* `docs/adr/0007-template-project-split-and-init.md`; `tpl-077`, `tpl-083`

## Context & Scope

The suite went from 62 s to 312 s in two days. Seven tasks in a row added their tests to the one file that their `touches:` named, `captain.bats`, until it had 169. A file is the smallest unit that runs in parallel, so everything waited for it. No rule told the planner, the Worker or the Reviewer to do it differently.

In scope:
* **Short rules where tests are planned, written and reviewed.** They hold for every project, so they name no test tool, except in examples:
  * `plan-tasks`: a new topic gets a test file of its own in `touches:`, not the biggest existing one.
  * `work-task`: one file per topic, with the shared setup in a helper. Expensive setup (repositories, clones, servers) only for the tests that need it, or made once and copied. No real waiting where the code's time limit can be shortened for the test.
  * `review-task`, under Test Rigor: a file that collects several topics, expensive setup for tests that don't need it, and avoidable waiting are findings. The Reviewer sees this in the diff and runs nothing for it.
* **A limit that can't fail at random:** a test in `tests/test-template.bats` counts the tests of each file in `tests/` and fails above 50, with a message that says to split the file by topic. Files that have more today are listed there with their present number as their own limit, which may only go down. The number of tests is a rough measure of time, but it is the same on every machine and under every load. It stops the next `captain.bats` in the PR that makes it too big.
* **The runner says where the time goes:** at the end it prints the three slowest files. If one file was still running alone for 30 s or more after all others had finished, it adds a note that names the file and this time. The note changes nothing else. `captain.bats` ran alone for about 80 s in CI before `tpl-083`.

Out of scope:
* Limits in seconds or CPU time that fail or warn: they depend on the load and the machine. The suite takes 112 to 117 s alone and 176 s beside a second gate.
* Splitting the files that are over 50 today, or changing what a test checks. Merging tests to stay below the limit is not a way out; `work-task` says so.
* `.github/` (`tpl-084`).

## Acceptance Criteria

* [ ] The three skills have the rules, each in a few lines, and refer to no file that `just init-project` deletes.
* [ ] The limit is tested with folders of its own: 50 tests pass and 51 fail; a listed file passes at its number and fails one above it; a listed file that is gone, or that could have a lower number, fails with a message that says how to update the list.
* [ ] On today's `tests/` the limit passes, and the list holds exactly the files with more than 50 tests.
* [ ] The output names the three slowest files, or fewer if there are fewer. The note appears for a file that runs alone for long enough at the end, and not for an even suite, a single file or `TEST_JOBS=1`. Its tests shorten the 30 s instead of waiting for them.
* [ ] Neither the three slowest files nor the note changes the exit code or hides a failed test.

## Verification

* `bats tests/test-template.bats`, for the Worker while it works; the gate covers it
