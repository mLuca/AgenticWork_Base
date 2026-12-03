---
id: "tpl-005"
title: "Add bats test suite for hooks, version-bump guard, init-project, container init, and task workflow"
status: completed
priority: medium
dependencies: ["tpl-001", "tpl-002", "tpl-003", "tpl-004", "tpl-007"]
touches:
  - "tests/"
  - "template.just"
  - ".github/workflows/template-ci.yml"
tags: ["template-maintenance", "testing", "bats", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-03
---

# Add `bats` Test Suite for Template Scripts and Guardrails

## Reference

* `docs/reviews/2026-12-02-template-review.md` (Structure #4: tests for template scripts)
* `tasks/template-repo-task/.worklogs/tpl-004.md` (`FOLLOW-UP:` bats coverage for `scripts/task-workflow.sh`)

## Context & Scope

In scope:
* Add a focused `bats` test suite under `tests/` covering the trickiest script logic in temporary directories:
  * `.githooks/pre-push`: blocks `main`/`master` pushes & deletions, blocks force pushes, reports "fetch first" on unfetched `$remote_sha`, allows fast-forward feature branch pushes.
  * `check-image-version-bump`: rejects Dockerfile edits without `VERSION` change, rejects non-increasing versions (`0.2.1 -> 0.2.0`), passes on proper bumps and unrelated changes.
  * `agent-container-init.sh`: idempotent `safe.directory`, converges new managed `agy` deny rules into an existing `settings.json` without overwriting user keys, chains `PROMPT_COMMAND`, creates `.claude/skills` symlink.
  * `just init-project`: refuses when `origin` points to `AgenticWork_Base`, refuses when `.agentic-template` is missing, and deletes all template-only paths cleanly in a simulated derived repo.
  * `scripts/validate-jsonc.js`: accepts `//` and `/* */` comments and trailing commas, keeps `//`, `/*` and `,]` that appear *inside* strings (including after escaped quotes), and rejects malformed JSON with a non-zero exit.
  * `scripts/task-workflow.sh` (ADR-0006 lifecycle, added by tpl-004; during tpl-004 a throwaway 73-case harness covered these, so port the scenarios rather than starting from scratch):
    * `check-approvals`: `completed` without `approved` fails and with it passes (inline and block `tags:` lists); a `human` tag present on the base exempts, one added in the same change does not; already-completed tasks and README/worklog edits are not re-checked; a new file added as `completed` fails; YAML comments (`status: completed  # x`, quoted status with a comment, comment lines and trailing comments in `tags:`, a commented-out `- approved`) cannot bypass or falsely fail the check, and a `#` inside quotes is not a comment; renames are followed to their source path (renamed completed or human-gate task passes, renamed and newly completed without `approved` fails); a missing base ref fails loudly.
    * `handoff`: refuses on `main`, on a detached HEAD, for a `pending` task, with uncommitted code, for rounds outside 1–3, for an unknown id, and for a round already handed off; a failing gate leaves task state untouched; success sets `in-review`, writes the worklog entry, commits only `tasks/`, leaves a clean tree, and prints exactly one envelope line on stdout with the right `commit=`/`worktree=`.
    * `verdict`: requires `WORKER_TREE`, a known kind and a summary; refuses a round with no Worker handoff, a duplicate Reviewer round, a task not `in-review`, and `changes` on Round 3; `approve` adds `approved` and keeps `in-review`, `changes` sets `in-progress`, `block` sets `blocked`; it never creates a commit in the Worker's tree.
    * `record-verdict`: refuses on `main`; commits the verdict; fails with nothing to commit; `complete` refuses without `approved`, with unreviewed changes outside `tasks/`, or with a bogus mode, and on success sets `completed` while keeping `approved`.
    * `active`: lists each `task/*` branch with its committed status and tags, shows a branch with no task state, and leaves the tree untouched.
    * Pitfalls seen in tpl-004: run against the **real** `taskmd` in the base image (a stub hid that worklog writes need `worklogs: true` in a `.taskmd.yaml` in each temp repo); give the Reviewer side a real clone of the Worker repo, not an empty directory; only stub the gate (`just <gate>`).
* Fix `check-image-version-bump` (tpl-003 review, non-blocking note): it diffs committed history (`ref..HEAD`) but reads the new `base-image/VERSION` from the working tree, so local runs with an uncommitted `VERSION` edit can disagree with CI. Read the new version from `HEAD` (`git show HEAD:base-image/VERSION`) so both sides of the comparison come from commits; cover it with a test that leaves an unstaged `VERSION` edit in place.
* Wire `bats tests/` into `template.just` (`check-template`) and `.github/workflows/template-ci.yml` (and add `tests/` to `just init-project`'s delete list if template-only).

Out of scope:
* End-to-end live LLM tests requiring API keys/OAuth.

## Acceptance Criteria

- [ ] `bats tests/` passes inside the `0.2.1` base container and in `.github/workflows/template-ci.yml`.
- [ ] `check-image-version-bump` reads both versions from commits (`<ref>` and `HEAD`), so an unstaged `base-image/VERSION` edit does not change its verdict (covered by a `bats` test).
- [ ] All six script areas (`pre-push`, `check-image-version-bump`, `agent-container-init.sh`, `init-project`, `validate-jsonc.js`, `task-workflow.sh`) have both positive and negative test cases; `task-workflow.sh` covers every scenario listed above.
- [ ] `just init-project` removes template-only `tests/` in derived projects so derived projects start clean.

## Verification

```bash
bats tests/
just check-template
```
