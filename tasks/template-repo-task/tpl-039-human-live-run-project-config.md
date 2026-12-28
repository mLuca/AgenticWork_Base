---
id: "tpl-039"
title: "Human gate: change a setting in .agenticwork.json for good and see it take effect"
status: completed
priority: low
dependencies: ["tpl-038"]
touches: []
tags: ["template-maintenance", "project-config", "human"]
verify:
  - type: assert
    check: "The PR that set agents.reviewer to agy was published with just publish and listed .agenticwork.json under Gate changes; after its merge, just herdr-start without arguments started claude as the Worker and agy as the Reviewer"
completed_at: 2026-12-28
---

# Human Gate: A Settings Change, Live

## Reference

* `docs/specs/0003-project-configuration.md` §8 (live check)

## Context & Scope

The recipes read `.agenticwork.json` only from `main`, so a setting can be tried live only once it is merged. Merge only values you want to keep: temporary ones cost a second PR to undo them and show little that the tests don't.

1. A Worker publishes a PR with `just publish` that sets `agents.reviewer` to `agy`. The built-in default is `codex`, so a start with `agy` can only come from the file. Its body must list `.agenticwork.json` under **Gate changes**. Merge it.
2. The next time you restart the workspace anyway, for example for `tpl-045`: `just herdr-stop`, then `just herdr-start` without arguments. `WORKER_AGENT` and `REVIEWER_AGENT` must not be set, because they win over the file.

**Covered by tests only,** with `gh` stubbed: the limit `pr.max_open` (`tests/agent-flow.bats`), and `pr.ci_timeout_minutes` and `pr.ready_on_green` (`tests/agent-pr.bats`). Live, the recipes have run only with the default values. If one of these settings is changed for good later, check then that it takes effect.

## Acceptance Criteria

* [x] The `verify` block holds.
* [x] Gaps are recorded as `FOLLOW-UP:` in this task's worklog.
