---
id: "tpl-072"
title: "Document Buddy and Captain in README, the explainer and task 001"
status: completed
priority: medium
dependencies: ["tpl-071"]
touches:
  - "README.md"
  - "explainer/index.html"
  - "tasks/001-configure-project-toolchain.md"
  - "tasks/README.md"
tags: ["template-maintenance", "host-modes", "docs", "approved"]
verify:
  - type: bash
    run: "for f in README.md explainer/index.html tasks/001-configure-project-toolchain.md; do grep -q 'captain.allowed' \"$f\" || { echo \"$f does not name captain.allowed\"; exit 1; }; done"
completed_at: 2026-12-31
---

# Docs for the Host Modes

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.8, §6
* `docs/adr/0015-host-assistant-modes.md` ("Consequences")

## Context & Scope

In scope:
* **`README.md`:** the two modes and how to choose; how to allow Captain mode, choose and change the place of the clone, start a run in the chat, follow it, and stop it; `scripts/captain.sh` in the list of scripts.
* **What the human should know before allowing it,** in plain words: GitHub can't tell a Captain from the human, a change can reach `main` without a human having seen it, a run has no time limit unless one is named, and which PRs still wait for the human.
* **`explainer/index.html`:** the human gates, the safety table, the "Only you merge" passages, the glossary, the scripts list, and what `init-project` keeps.
* **`tasks/001`:** the built-in default is off, but `just init-project` keeps the template's `.agenticwork.json`, which may say `true` after `tpl-073`. The step that reviews the file therefore says: set `captain.allowed` to `false`, or remove it, unless you want Captain mode in this project.
* **`tasks/README.md`,** where it says who merges.

Out of scope:
* The status lines of the spec and the ADR: the Captain role updates them after `tpl-073`.

## Acceptance Criteria

* [ ] No passage in the touches says without qualification that only the human merges.
* [ ] The four facts for the human are in `README.md` and in the explainer.
* [ ] Files that derived projects keep cite ADR-0015, not spec 0004.
* [ ] `just check-template` passes.

## Verification

* The `grep` in the `verify` block
* `just check-template`
