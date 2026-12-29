---
id: "tpl-062"
title: "setup-github creates the approval ruleset and the tag creation ruleset, with an exact bypass list for each"
status: completed
priority: high
dependencies: ["tpl-061"]
touches:
  - ".github/rulesets/"
  - "scripts/setup-github.sh"
  - "template.just"
  - "tests/setup-github.bats"
  - "tests/init-project.bats"
tags: ["template-maintenance", "approval-gate", "github", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/setup-github.bats tests/init-project.bats"
completed_at: 2026-12-29
---

# The Approval and Tag Creation Rulesets

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.4 (rulesets, read-back; amended 2026-12-29 for the tags), §5, §7
* `docs/specs/0003-project-configuration.md` §4.3, §4.4
* `docs/adr/0013-agent-agnostic-guards.md` Decision 2

## Context & Scope

In scope:
* **`.github/rulesets/approval-main.json`,** named `Human approval for main`: one `pull_request` rule on `refs/heads/main` with 1 approval, `dismiss_stale_reviews_on_push` and `require_last_push_approval`, and the merge methods of `main.json`. Its only bypass actor is the repository admin role (`RepositoryRole`, id 5; GitHub's REST documentation doesn't list the ids, so `tpl-065` confirms it live) in `pull_request` mode. It is applied only when the gate is `approval`, and `just init-project` keeps it.
* **`.github/rulesets/template-tag-creation.json`,** named `Tag creation`: only a `creation` rule, for `refs/tags/v*` and `refs/tags/base-image/v*`, with the admin role in `always` mode. It is applied in the template whatever the gate is, and `just init-project` deletes it.
* **`Base image tags` and `Release tags` don't change** and keep no bypass actors. A bypass covers a whole ruleset, so adding one there would let an admin login move or delete a published tag.
* **`approval` becomes a supported gate,** with its own tier 2 instructions: a machine user with write access, invited only to projects run with agents; a classic token with `public_repo` (public) or `repo` (private), never `workflow`, `admin:*` or `delete_repo`; at most 90 days, although GitHub offers no expiry. They also say that the human approves an agent's PR before merging it, and merges their own PRs through the bypass.
* **Read-back:** each ruleset must have exactly its expected bypass list, instead of an empty one for all. It compares `actor_id`, `actor_type` and `bypass_mode` and ignores other fields GitHub may add. A mismatch exits 1 and shows the ruleset's page.
* **Back to `human`:** if `Human approval for main` exists although the gate is `human`, the script names it and leaves it. With `--yes` it deletes it, but only if the rulesets could be listed (`HAS_RULESETS`). No other ruleset is ever deleted, and `--dry-run` never writes, not even with `--yes`.

Out of scope:
* What `publish` requires, and allowing `merge_gate` in the schema: `tpl-063`.
* Running it against this repository: `tpl-065`.

## Acceptance Criteria

* [ ] With `approval`, the approval ruleset is created or replaced; with `human` it is never created.
* [ ] The tag creation ruleset is applied with either gate, but only while `.agentic-template` exists.
* [ ] Tests pin `conditions.ref_name`, the rules and the bypass actors of both new files. A wrong tag pattern would let `tpl-065` create a tag that can't be deleted.
* [ ] With `approval` and tier 0 or 1, only that tier's instructions are printed, never the classic write token.
* [ ] For every ruleset, an extra, missing or different bypass actor or mode fails the read-back.
* [ ] With `human` and an existing approval ruleset: without `--yes` it is named and kept, with `--yes` only that one is deleted.
* [ ] In a private repository the instructions name `repo`, in a public one `public_repo`; both state the 90 days.
* [ ] `just init-project` keeps `approval-main.json` and deletes `template-tag-creation.json`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/setup-github.bats tests/init-project.bats`
* `just check-template`
