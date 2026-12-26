---
id: "tpl-018"
title: "Add just pick (eligible-task selection with in-flight, touches-overlap and PR-cap filters)"
status: completed
priority: high
dependencies: ["tpl-017", "tpl-028"]
touches:
  - "scripts/agent-flow.sh"
  - "tests/agent-flow.bats"
  - "justfile"
tags: ["template-maintenance", "agent-prs", "taskmd", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-flow.bats"
completed_at: 2026-12-26
---

# `just pick`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.3 (`pick`, offline option), §4.5, §4.6, §4.8 D4, §5, §7, §8 (amended 2026-12-24)
* `docs/adr/0012-agent-published-draft-prs.md` Decision 6

## Context & Scope

`taskmd next` returns one task and knows nothing about branches, PRs or the `human` tag. `just pick` gives agents a safe choice.

In scope:
* `pick` subcommand in `scripts/agent-flow.sh` and a `justfile` recipe.
* Run `sync-main` first (skipped with `--offline`), then walk **every** unblocked `pending` task in `taskmd`'s priority order and print the first that passes all filters. Skip:
  * tasks tagged `human`;
  * in-flight tasks: a local or remote `task/<id>-*` branch, or an open PR from one;
  * tasks whose `touches:` overlap an in-flight task's `touches:`, read from the task file on that task's branch. Overlap is path-prefix-aware (`scripts/` overlaps `scripts/task-workflow.sh`; equal paths overlap; `scripts-old/` does not overlap `scripts/`);
  * when `.agentic-template` exists, tasks without the `template-maintenance` tag.
* Stop when 2 agent PRs are open: open PRs from this repository (not forks) whose head matches `task/*`.
* `just pick --offline` (flag first, same `justfile` style as `start-task --offline` from `tpl-028`): skip `sync-main` and print the same warning that keeping `main` fresh is the human's job. Even offline, `cd` to the main checkout (`agh_main_root`) and refuse without `refs/heads/main`.
* Remote branch and PR lookups go through `scripts/agent-github.sh`. Without a token, `pick` still works from local and remote-tracking branches and says that open PRs could not be counted.
* Output: the task id on success (exit 0); on nothing eligible, exit 2 with one reason line, e.g. `next step needs the human: tpl-014`, `2 agent PRs open; waiting for a merge`, or `no eligible task`.

Out of scope:
* Replacing `just next-template` for humans; it stays.

## Acceptance Criteria

* [ ] `just pick` never returns a `human` task, an in-flight task, a task overlapping an in-flight task's `touches:`, or (in `AgenticWork_Base`) derived-project task `001`.
* [ ] It returns a later task when earlier ones are filtered out.
* [ ] It exits 2 at the 2-PR cap, counting only `task/*` heads from this repository.
* [ ] `just pick --offline` doesn't fetch, warns, works from another directory, and refuses without `refs/heads/main`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-flow.bats` (with `tests/stub-gh.bash`: each filter, prefix overlap and non-overlap, later-task selection, cap counting that ignores `plan/*`, `fix/*`, Dependabot and fork PRs, exit 2 messages, no-token mode, `--offline`)
* `just check-template`
