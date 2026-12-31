---
id: "tpl-079"
title: "Protect every rules and settings file of the agents, and list them as gate changes"
status: completed
priority: medium
dependencies: ["tpl-069"]
touches:
  - "scripts/captain.sh"
  - "scripts/agent-pr.sh"
  - "tests/captain.bats"
  - "tests/agent-pr-publish.bats"
tags: ["template-maintenance", "host-modes", "agent-prs", "approved"]
verify:
  - type: bash
    run: "bats tests/captain.bats tests/agent-pr-publish.bats"
completed_at: 2026-12-31
---

# Files That Steer the Agents

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.5 condition 5
* `docs/adr/0015-host-assistant-modes.md` Decision 3, `docs/adr/0012-agent-published-draft-prs.md`
* Follow-up of `tpl-069`

## Context & Scope

`check-pr` protects `AGENTS.md` and `.claude/settings.json`, but not `CLAUDE.md`, which imports the first, nor the other files that a CLI loads. A Captain could merge a change to them. `just publish` doesn't list them under **Gate changes** either, so the human isn't pointed to them.

In scope:
* **`scripts/captain.sh`:** the protected files of spec §4.5 as amended. Some entries are names that count in every folder. All of today's rules stay: upper and lower case, renamed and deleted files, and a file in the place of a folder.
* **The one exemption:** files in the root's `.agents/skills/<name>/`, unless the name is `captain`. It lifts only the rule for `.agents/`. A `CLAUDE.md` or `.mcp.json` in such a skill is still protected. So is something that is not a folder in the place of `.agents/skills` or of a skill.
* **Gate changes,** in `scripts/agent-pr.sh` and `scripts/captain.sh`: every protected file is one as well. All of `.agents/` stays a gate change, the skills included. `gate_changes` compares only plain paths from the root today, in the case they are written in, so the built-in entries need the same matching as in `captain.sh`. The entries of `pr.gate_paths` stay plain paths from the root.

Out of scope:
* `.vscode/`: a project that runs tasks from there adds it to `pr.gate_paths`.
* Docs: `tpl-071` and `tpl-072` describe the list, and refer to the script for its details.

## Acceptance Criteria

* [ ] For each protected entry, `check-pr` refuses a changed, a deleted and a renamed file. For the names that count in every folder, the tests cover the root and a subfolder.
* [ ] Files with similar names pass, for example `docs/CLAUDE.md.txt` and `src/claude/x`, and so does `.agents/skills/work-task/SKILL.md`. `.agents/skills/work-task/CLAUDE.md`, `.agents/skills/captain/SKILL.md`, `.agents/hooks.json` and `sub/.agents/skills/x/SKILL.md` are refused.
* [ ] `just publish` lists each of these files under **Gate changes**, and an entry of `pr.gate_paths` matches only from the root.
* [ ] A test fails if the built-in lists of both scripts differ, or if a protected file is no gate change.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats tests/agent-pr-publish.bats`
* `just check-template`
