---
id: "tpl-082"
title: "Docs: green drafts that wait for the human, and the one Docker that captain.sh sees"
status: completed
priority: low
dependencies: ["tpl-072"]
touches:
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "host-modes", "docs", "approved"]
completed_at: 2027-01-01
---

# Two Limits of Captain Mode

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.6, §5
* Follow-ups of `tpl-071` and `tpl-078`

## Context & Scope

Both behaviors stay as they are. Until now the human can't read about them where Captain mode is explained.

In scope:
* **Green drafts wait for the human.** With `pr.ready_on_green: false`, a green PR by the agents stays a draft until the human marks it ready, in Captain mode as well: `captain.sh` refuses drafts, and a host Captain doesn't mark them ready. So with this setting every agents' PR waits for the human once. In `README.md` this belongs to "Some PRs still wait for you" and to the setting's row in the settings table.
* **Only the selected Docker is seen.** For the place of the clone, `captain.sh` asks the one Docker that the `docker` command uses at that moment (its context, or `DOCKER_HOST`). It doesn't see containers of a second Docker on the same computer. If a remote Docker is selected, it sees none of this computer's containers. So the human has to make sure that no container of another Docker mounts the clone or the state folder. In `README.md` this belongs to the host check or to "Say where the Captain's clone goes".
* **`explainer/index.html`:** the same two points, in short, where it explains Captain mode.

Out of scope:
* Any change in behavior, and every script.
* Protected files: `AGENTS.md` and `.agents/skills/captain/SKILL.md`. The skill already says that the human marks such drafts ready.
* The note "State on 2026-12-31": it changes after `tpl-073`.

## Acceptance Criteria

* [ ] `README.md` and the explainer say both things, each with what it means for the human and not only as a fact about the script.
* [ ] They agree with spec 0004 §4.6 and §5, with the captain skill, and with what `scripts/captain.sh` and `scripts/agent-pr.sh` do.
* [ ] No other file changes, apart from `tasks/`.

## Verification

* Read both passages next to `require_place` and `check_pr` in `scripts/captain.sh`
* `just check-template` (run by `just handoff`), which includes the docs drift checks
