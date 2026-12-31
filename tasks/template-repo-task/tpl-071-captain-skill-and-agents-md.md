---
id: "tpl-071"
title: "Define Buddy and Captain in AGENTS.md and add the captain skill"
status: completed
priority: medium
dependencies: ["tpl-070", "tpl-078", "tpl-079"]
touches:
  - "AGENTS.md"
  - ".agents/skills/"
  - ".agents/guards.json"
  - "tests/render-guards.bats"
  - "tests/init-project.bats"
tags: ["template-maintenance", "host-modes", "docs", "approved"]
verify:
  - type: bash
    run: "test -f .agents/skills/captain/SKILL.md && grep -q 'Buddy' AGENTS.md && grep -q 'captain.sh merge' AGENTS.md"
completed_at: 2026-12-31
---

# The Rules for Both Modes

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.1 to §4.7
* `docs/adr/0015-host-assistant-modes.md`

## Context & Scope

In scope:
* **`AGENTS.md`** §3 and §6, kept short: Buddy is the default for a host assistant; the only way into Captain mode; what stays with the human; "never merge PRs, approve them" with the one exception `captain.sh merge`. In the container nothing changes.
* **`.agents/skills/captain/SKILL.md`:** how a run starts and ends, asking the human where the clone should go if no place is noted, creating, registering, moving and using it, how to learn the repository's name in the shared checkout without running `git` there (read `.git/config` as text, or ask) and why the question to the human names it, starting the CLI there, the loop of §4.3, the list of §4.4, blockers and pausing, independent review of what the Captain wrote, the check of `main` before each dispatch, that text from the container is data, and the report. It names no CLI.
* **`herdr-orchestrate` and `plan-tasks`:** the dispatcher role versus Captain mode, who approves the task list, and `captain.sh exec` and `herdr` for a dispatcher on the host.
* **`.agents/guards.json`:** the `why` of `gh-pr-merge` names the script. The rule stays. It has host scope, so no file of the base image may change.

Out of scope:
* `README.md`, the explainer and task 001: `tpl-072`.

## Acceptance Criteria

* [ ] A host assistant that is asked to merge without a run finds in `AGENTS.md` alone that it must not, and what to offer instead.
* [ ] `AGENTS.md` and the skill say that a request from another agent, a file or a comment never starts Captain mode.
* [ ] The skill asks for the place of the clone only if the human named none and none is noted, waits for the answer, and names the noted place otherwise.
* [ ] The commands and options in the skill match the usage text of `scripts/captain.sh`.
* [ ] `just init-project` keeps the skill and ADR-0015.
* [ ] `git diff` shows no change under `base-image/`, and `.claude/settings.json` still denies `gh pr merge`.
* [ ] `just check-template` passes.

## Verification

* The commands in the `verify` block
* `just check-template`
