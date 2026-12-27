---
id: "tpl-039"
title: "Human gate: live run of a pair with changed .agenticwork.json values"
status: pending
priority: low
dependencies: ["tpl-038"]
touches: []
tags: ["template-maintenance", "project-config", "human"]
verify:
  - type: assert
    check: "With pr.max_open 1 and a changed pr.ci_timeout_minutes merged to main, one pair took a task from just pick to a ready PR, a second just pick exited 2 while that PR was open, and just herdr-start without arguments started the configured CLIs"
---

# Human Gate: Live Run With a Changed Config

## Reference

* `docs/specs/0003-project-configuration.md` §8 (live run)

## Context & Scope

1. On a branch, set `pr.max_open` to `1`, `pr.ci_timeout_minutes` to another value and swap the two CLIs in `agents`. Merge that PR. Its body must list `.agenticwork.json` under **Gate changes**.
2. Start the workspace with `just herdr-start` (no arguments) and let the pair take any open task to a ready PR. `tpl-040` is a good candidate if it's still open.
3. Run `just pick` again while that PR is open.
4. Set the values you want to keep.

## Acceptance Criteria

* [ ] The `verify` block holds.
* [ ] `pr-status` reports the configured number of minutes.
* [ ] Gaps are recorded as `FOLLOW-UP:` in this task's worklog.
