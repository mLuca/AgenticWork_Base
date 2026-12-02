---
id: "tpl-005"
title: "Add bats test suite for hooks, version-bump guard, init-project, and container init"
status: pending
priority: medium
dependencies: ["tpl-001", "tpl-002", "tpl-003", "tpl-007"]
touches:
  - "tests/"
  - "template.just"
  - ".github/workflows/template-ci.yml"
tags: ["template-maintenance", "testing", "bats"]
verify:
  - type: bash
    run: "just check-template"
---

# Add `bats` Test Suite for Template Scripts and Guardrails

## Reference

* `docs/reviews/2026-12-02-template-review.md` (Structure #4: tests for template scripts)

## Context & Scope

In scope:
* Add a focused `bats` test suite under `tests/` covering the trickiest script logic in temporary directories:
  * `.githooks/pre-push`: blocks `main`/`master` pushes & deletions, blocks force pushes, reports "fetch first" on unfetched `$remote_sha`, allows fast-forward feature branch pushes.
  * `check-image-version-bump`: rejects Dockerfile edits without `VERSION` change, rejects non-increasing versions (`0.2.1 -> 0.2.0`), passes on proper bumps and unrelated changes.
  * `agent-container-init.sh`: idempotent `safe.directory`, converges new managed `agy` deny rules into an existing `settings.json` without overwriting user keys, chains `PROMPT_COMMAND`, creates `.claude/skills` symlink.
  * `just init-project`: refuses when `origin` points to `AgenticWork_Base`, refuses when `.agentic-template` is missing, and deletes all template-only paths cleanly in a simulated derived repo.
  * `scripts/validate-jsonc.js`: accepts `//` and `/* */` comments and trailing commas, keeps `//`, `/*` and `,]` that appear *inside* strings (including after escaped quotes), and rejects malformed JSON with a non-zero exit.
* Fix `check-image-version-bump` (tpl-003 review, non-blocking note): it diffs committed history (`ref..HEAD`) but reads the new `base-image/VERSION` from the working tree, so local runs with an uncommitted `VERSION` edit can disagree with CI. Read the new version from `HEAD` (`git show HEAD:base-image/VERSION`) so both sides of the comparison come from commits; cover it with a test that leaves an unstaged `VERSION` edit in place.
* Wire `bats tests/` into `template.just` (`check-template`) and `.github/workflows/template-ci.yml` (and add `tests/` to `just init-project`'s delete list if template-only).

Out of scope:
* End-to-end live LLM tests requiring API keys/OAuth.

## Acceptance Criteria

- [ ] `bats tests/` passes inside the `0.2.1` base container and in `.github/workflows/template-ci.yml`.
- [ ] `check-image-version-bump` reads both versions from commits (`<ref>` and `HEAD`), so an unstaged `base-image/VERSION` edit does not change its verdict (covered by a `bats` test).
- [ ] All five script areas (`pre-push`, `check-image-version-bump`, `agent-container-init.sh`, `init-project`, `validate-jsonc.js`) have both positive and negative test cases.
- [ ] `just init-project` removes template-only `tests/` in derived projects so derived projects start clean.

## Verification

```bash
bats tests/
just check-template
```
