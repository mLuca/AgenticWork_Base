---
id: "tpl-031"
title: "Move sh_quote and the open-PR lookup into agent-github.sh"
status: completed
priority: low
dependencies: ["tpl-020"]
touches:
  - "scripts/agent-github.sh"
  - "scripts/agent-pr.sh"
  - "scripts/task-workflow.sh"
  - "tests/agent-github.bats"
  - "tests/agent-pr.bats"
  - "tests/task-workflow.bats"
tags: ["template-maintenance", "agent-prs", "github", "refactor", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-github.bats tests/agent-pr.bats tests/task-workflow.bats"
completed_at: 2026-12-27
---

# Shared PR Helpers in `agent-github.sh`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.3 (script layout: `agent-github.sh` is the shared library)
* `tasks/template-repo-task/.worklogs/tpl-020.md` (the promoted follow-up)

## Context & Scope

`tpl-020` left two helpers duplicated, because `scripts/agent-github.sh` was outside its touches:

* `sh_quote` (quote a value for a command the human pastes) exists in both `scripts/agent-pr.sh` and `scripts/task-workflow.sh`.
* The open-PR lookup for a branch (`gh pr list --head <branch> --base main --state open`, forks left out) exists as `open_pr_url` in `agent-pr.sh` and `find_open_pr` in `task-workflow.sh`, with slightly different fields.

In scope:
* Move `sh_quote` into the library as `agh_sh_quote`, and add one open-PR lookup (for example `agh_open_pr <repo> <branch>`, printing the fields both callers need). Both scripts use them; the local copies are removed.
* Behaviour stays the same: every existing bats test passes unchanged, apart from tests that move with the functions.
* `tests/agent-github.bats` covers the moved helpers directly: quoting of `'`, spaces and empty values; fork PRs left out; no open PR gives empty output.

Out of scope:
* The other `gh pr list` calls in `scripts/agent-flow.sh` (`pick` and `cleanup-merged`), which ask different questions.
* Any change to recipe output or exit codes.

## Acceptance Criteria

* [ ] `sh_quote`, `open_pr_url` and `find_open_pr` no longer exist outside `scripts/agent-github.sh`; the library versions are tested directly.
* [ ] All existing tests for `publish`, `pr-status`, `close-superseded` and `reopen` pass.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-github.bats tests/agent-pr.bats tests/task-workflow.bats`
* `just check-template`
