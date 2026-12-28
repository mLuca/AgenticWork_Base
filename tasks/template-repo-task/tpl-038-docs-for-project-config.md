---
id: "tpl-038"
title: "Document .agenticwork.json and let task 001 review it"
status: completed
priority: medium
dependencies: ["tpl-036", "tpl-037"]
touches:
  - "AGENTS.md"
  - "README.md"
  - "explainer/index.html"
  - "tasks/001-configure-project-toolchain.md"
  - "tasks/README.md"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - "justfile"
tags: ["template-maintenance", "project-config", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "grep -q 'agenticwork.json' AGENTS.md && grep -q 'agenticwork.json' README.md && grep -q 'agenticwork.json' explainer/index.html && grep -q 'agenticwork.json' tasks/001-configure-project-toolchain.md"
completed_at: 2026-12-28
---

# Docs for the Project Configuration

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.6 (docs row), §6

## Context & Scope

In scope, for the keys that exist after `tpl-037`:
* **`AGENTS.md`:** where a project's settings live (§1 or §2), and the places in §3 and §5 that state a fixed value: 2 open agent PRs, 600 seconds, marking the PR ready on green.
* **`README.md`:** the keys with their defaults, the precedence, and that a change takes effect once it is merged to `main`.
* **`explainer/index.html`:** the file, and every fixed 50 minutes, 2 PRs or 600 seconds.
* **`tasks/001`:** a step to review the file. Set the CI wait to the project's own CI (50 minutes suits the template's image build), and replace the template's `base-image` gate path with the project's manifests and linter configs.
* **`tasks/README.md`** and the **`work-task` skill:** fixed timeouts, and what the Worker reports when `ready_on_green` is `false`.
* **`herdr-orchestrate` skill:** the step on `just pick` gives 2 open agent PRs as the fixed limit.
* **`justfile`, comments only:** `pr-status` says "default 50 minutes" and that it always marks the PR ready on green (follow-up from `tpl-037`).

Out of scope:
* `github.tier` and `github.merge_gate`. They're documented when they exist.

## Acceptance Criteria

* [ ] No document in the touches states the configurable values as fixed.
* [ ] Every documented key exists in the reader, with the same default.
* [ ] Task 001 has the review step.
* [ ] `just check-template` passes.

## Verification

* The `grep` in the `verify` block
* `just check-template`
