---
id: "tpl-024"
title: "Update AGENTS.md, the four workflow skills, README, explainer and .env.example for agent-published PRs"
status: completed
priority: high
dependencies: ["tpl-018", "tpl-020", "tpl-021", "tpl-022"]
touches:
  - "AGENTS.md"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/review-task/SKILL.md"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - ".agents/skills/plan-tasks/SKILL.md"
  - "README.md"
  - "explainer/index.html"
  - ".env.example"
  - "tasks/README.md"
tags: ["template-maintenance", "agent-prs", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "AGENTS.md §3 and §6, the four skills, README, explainer and .env.example describe the same lifecycle: cleanup-merged, pick, start-task, claim, review, complete, publish, pr-status, reopen on red/conflict/change requests, ready on green; the token lives only in .env and is read by recipes; the merge stays human"
completed_at: 2026-12-27
---

# Docs and Skills for Agent-Published PRs

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.4, §4.5, §4.6, §4.7, §4.10, §6, §7
* `docs/adr/0012-agent-published-draft-prs.md` (Follow-up / Doc Impact)

## Context & Scope

The recipes exist after `tpl-017`–`tpl-022`; this task makes every document and skill describe them, so agents follow the new lifecycle.

In scope:
* `AGENTS.md` §3 (Execute and Merge stages, Fast Lane publishing) and §6 (guardrails: only recipes push or call `gh`; never read `.env`; never merge; Tier 2 only when `publish` verifies it), and §5's recipe list.
* `.agents/skills/work-task/SKILL.md`: always a worktree (`just start-task`), `just pick` when self-picking, publish/pr-status/reopen loop, exit codes 2 and 3, envelopes.
* `.agents/skills/review-task/SKILL.md`: the Reviewer never pushes or needs the token; red CI and change requests arrive as new rounds via `reopen`.
* `.agents/skills/herdr-orchestrate/SKILL.md`: Captain loop (`cleanup-merged`, `pick`, explicit ids), the 2-PR cap and `touches:` overlap, cleanup inside the container.
* `.agents/skills/plan-tasks/SKILL.md`: the Captain publishes `plan/*` branches with `just publish`; tasks replacing an outside PR name it for `close-superseded`; tasks needing an outside base name it for `start-task`.
* `README.md` (Quick Start and Daily Workflow), `explainer/index.html` (workflow diagram and recipe table), `tasks/README.md`.
* The agent GitHub layer itself, in README's "Architecture at a Glance" and in the explainer: the scripts (`scripts/agent-github.sh` as the shared library, `scripts/agent-flow.sh`, `scripts/agent-pr.sh`, `scripts/setup-github.sh`), that only recipes read the token from `.env` and no pane has it in its environment, the push allow list, the fail-closed rule check, and the exit codes (0, 1, 2 idle, 3 needs host). In `AgenticWork_Base` these two files play the role `docs/architecture.md` plays in derived projects, which stays a placeholder here (spec 0001 §6). Promoted from `tpl-016`'s worklog.
* `.env.example`: Tier 2 permission table, `.env`-only delivery read by recipes (`runArgs` stays commented), `just setup-github` as the per-project step, Tier 0 fallback and exit 3.
* The Tier 0 workflow for a private repository without a token (spec 0001 §4.6): `sync-main` exits 3, the human runs `git pull --ff-only` on the host, then the Worker uses `just start-task --offline` and `just pick --offline`. Document it in `work-task`, `herdr-orchestrate`, README and `.env.example`.

Out of scope:
* ADR status lines (done when ADR-0012 was accepted).
* The `agy` deny rule: `tpl-026`.

## Acceptance Criteria

* [ ] All listed files describe the same lifecycle as spec 0001 §4.4–§4.6, with no remaining instruction for the human to push, fetch, create worktrees or clean up in Tier 2.
* [ ] Tier 0 instructions remain correct for projects without a token.
* [ ] README's "Architecture at a Glance" and the explainer describe the agent GitHub layer (scripts, token handling, push allow list, rule check, exit codes).
* [ ] `just check-template` passes (including the explainer drift check).

## Verification

* `just check-template`
* Read-through against spec 0001 §4.4–§4.6.
