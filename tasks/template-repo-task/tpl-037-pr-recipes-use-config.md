---
id: "tpl-037"
title: "pick, pr-status and publish take their limits and gate paths from .agenticwork.json"
status: completed
priority: medium
dependencies: ["tpl-035"]
touches:
  - "scripts/agent-flow.sh"
  - "scripts/agent-pr.sh"
  - "tests/agent-flow.bats"
  - "tests/agent-pr.bats"
tags: ["template-maintenance", "project-config", "agent-prs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-flow.bats tests/agent-pr.bats"
completed_at: 2026-12-28
---

# PR Recipes Use the Config

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.1, §4.6, §5

## Context & Scope

In scope:
* **`pick`:** the limit is `pr.max_open` instead of `MAX_AGENT_PRS=2`. It reads the value after syncing `main`, so a change that was just merged counts.
* **`pr-status`:** the default wait is `pr.ci_timeout_minutes`. With `pr.ready_on_green: false` it prints `[CI:GREEN]`, leaves the PR a draft, and says on stderr that the human marks it ready. The commands it prints for the host when it exits 3 then leave out `gh pr ready` too.
* **`publish`:** **Gate changes** covers the built-in `GATE_PATHS`, `.agenticwork.json` (now built in) and `pr.gate_paths`. Entries are plain paths, not Git pathspecs: `:(exclude)scripts` or `*` must not hide or widen anything. `publish` passes the paths to `git diff` as pathspecs today, so use `git --literal-pathspecs` or compare the names literally.

Out of scope:
* Tier, merge gate and `just merge` (spec steps 2 and 3).

## Acceptance Criteria

* [ ] With `max_open: 1`, `pick` exits 2 while one agent PR is open; without a config the limit is still 2.
* [ ] `pr-status` waits for the configured time, and its argument still wins.
* [ ] With `ready_on_green: false`, no `gh pr ready` is called on green or printed for the host; the envelope and exit code don't change.
* [ ] A change to `.agenticwork.json`, or below a path from `pr.gate_paths`, is listed under **Gate changes**. The built-in paths are always listed, whatever the config says.
* [ ] A branch that removes entries from its own copy of the file doesn't change what is listed for its PR.
* [ ] An invalid config on `main` stops the recipe before it pushes anything.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-flow.bats tests/agent-pr.bats`
* `just check-template`
