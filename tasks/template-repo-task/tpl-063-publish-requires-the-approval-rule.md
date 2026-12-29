---
id: "tpl-063"
title: "Add github.merge_gate: with approval, the recipes push only if main requires the human's approval"
status: completed
priority: high
dependencies: ["tpl-060", "tpl-062"]
touches:
  - "scripts/agent-config.sh"
  - "scripts/agent-github.sh"
  - ".agenticwork.json"
  - "README.md"
  - "tests/agent-config.bats"
  - "tests/agent-github.bats"
  - "tests/agent-flow.bats"
  - "tests/agent-pr.bats"
  - "tests/task-workflow.bats"
tags: ["template-maintenance", "approval-gate", "project-config", "agent-prs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-config.bats tests/agent-github.bats tests/agent-flow.bats tests/agent-pr.bats tests/task-workflow.bats"
completed_at: 2026-12-29
---

# `publish` Checks the Declared Merge Gate

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.4 ("Recipes and docs"), §5, §7
* `docs/specs/0003-project-configuration.md` §4.1, §4.4, §5

## Context & Scope

In scope:
* **Schema:** `github.merge_gate` is `approval` or `human`, default `human`. `agent` stays invalid until step 3 of spec 0003 builds `just merge`.
* **`agh_verify_main_rules`:** with `approval`, at least one `pull_request` rule active on `main` must have all three: 1 or more approvals, `dismiss_stale_reviews_on_push` and `require_last_push_approval`. The three may not be spread over several rules. If none qualifies, it exits 3 with the usual fallback, says what is missing and names `just setup-github`. Every caller gets the check, because each one pushes: `publish`, `reopen` and the remote deletion in `cleanup-merged`.
* With `human` it checks today's rules only, also when the approval ruleset exists.
* `.agenticwork.json` gets `"merge_gate": "human"`, and the settings table in `README.md` its row. The switch to `approval` is `tpl-065`.

`rules/branches/main` doesn't show bypass actors or tag rulesets; `setup-github` checks those.

Out of scope:
* `merge_gate: "agent"` and `just merge` (spec 0003 step 3), and the docs beyond the table row (`tpl-064`).

## Acceptance Criteria

* [ ] The reader accepts `approval` and `human`, and rejects `agent` and anything else naming `github.merge_gate`.
* [ ] With `approval` and the two `pull_request` rules of `PRs for main` and `Human approval for main`, `publish` pushes. One test feeds the rules of the tracked `main.json` and `approval-main.json` to the check, so the files and the check can't drift apart.
* [ ] With `approval` and no qualifying rule, `publish`, `reopen` and the remote deletion exit 3 and push nothing. Tests cover a missing rule, 0 approvals, each push setting off, and the settings spread over two rules.
* [ ] With `human`, or without the key, the calls and results are the same as before.
* [ ] A branch that declares `human` in its own copy doesn't change the check.
* [ ] `just check-template` passes.

## Verification

* The bats files in the `verify` block
* `just check-template`
