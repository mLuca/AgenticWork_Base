---
id: "tpl-064"
title: "Document github.tier and the approval gate, and let task 001 choose them"
status: completed
priority: medium
dependencies: ["tpl-063"]
touches:
  - "AGENTS.md"
  - "README.md"
  - ".env.example"
  - "explainer/index.html"
  - "tasks/001-configure-project-toolchain.md"
  - "tasks/README.md"
  - ".agents/skills/work-task/SKILL.md"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - "justfile"
tags: ["template-maintenance", "approval-gate", "docs", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "for f in AGENTS.md README.md .env.example explainer/index.html tasks/001-configure-project-toolchain.md; do grep -q 'merge_gate' \"$f\" || { echo \"$f does not name merge_gate\"; exit 1; }; done"
completed_at: 2026-12-29
---

# Docs for Tiers and the Approval Gate

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.4, §6
* `docs/specs/0003-project-configuration.md` §4.3, §4.4 ("Defaults"), §4.6 (docs row), §6

## Context & Scope

In scope, for `github.tier` and the gates `human` and `approval`:
* **`AGENTS.md`** §2, §3 and §6: where the two settings live, the merge step per gate, whose token `.env` holds, and that "the token could merge" is true only for `human`. The rule that no agent approves or merges stays, in both gates.
* **`README.md`:** "Architecture at a Glance" ("The merge is a rule, not a wall"), the Tier 2 steps per gate, how to choose (`approval` for public or shared projects, `human` for one account), and the merge step.
* **The human's routine with `approval`:**
  * an agent's PR: approve, then merge; a push after the approval voids it, and it has to be approved again;
  * your own PR: merge it through the bypass; every required check still applies;
  * an agent's branch that you pushed yourself, for example because it changes a workflow file: your own approval doesn't count for your own push, so it goes through the bypass too.
* **Choose first, then run `setup-github`:** `just init-project` keeps the template's `.agenticwork.json`, and after `tpl-065` that file declares `approval`. The setup steps in `README.md`, `explainer/index.html` and `tasks/001` therefore have the human set `github.tier` and `github.merge_gate` before `just setup-github`. Otherwise a new project gets the approval ruleset without having asked for it.
* **`.env.example`:** the token per tier and gate.
* **`explainer/index.html`:** the safety table, the token and ruleset cards, the setup steps, the glossary, the "Only you merge" callout, and the lists of files that `init-project` keeps and removes.
* **`tasks/001`:** also the machine user's steps for `approval`.
* **Skills, `tasks/README.md` and `justfile` comments,** where they say who merges, what the token can do, or which options `setup-github` has.

Out of scope:
* `merge_gate: "agent"`: documented when it exists.
* Specs and ADRs: the Captain updates their status lines after `tpl-065`.

## Acceptance Criteria

* [ ] No document in the touches says that every token can merge, or that Tier 2 always uses a fine-grained token.
* [ ] All three setup guides name both settings before the step that runs `just setup-github`.
* [ ] The three cases of the human's routine are in `README.md` and in the explainer.
* [ ] The documented values, defaults and token scopes match the reader and `setup-github`'s output.
* [ ] Files that derived projects keep don't depend on specs 0002 and 0003, which `init-project` deletes; they cite the ADRs.
* [ ] `just check-template` passes.

## Verification

* The `grep` in the `verify` block
* `just check-template`
