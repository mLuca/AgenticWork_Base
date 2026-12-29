---
id: "tpl-052"
title: "Strict JSON for .json files, exact round matching in the worklog, and small corrections"
status: completed
priority: low
dependencies: []
touches:
  - "scripts/validate-jsonc.js"
  - "tests/validate-jsonc.bats"
  - "justfile"
  - "scripts/task-workflow.sh"
  - "tests/task-workflow.bats"
  - ".agents/skills/brainstorm-spec/SKILL.md"
  - ".github/dependabot.yml"
  - "scripts/build-base-image.sh"
  - "tests/build-base-image.bats"
  - "explainer/index.html"
tags: ["template-maintenance", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-29
---

# Strict JSON, Round Matching and Small Corrections

## Reference

* `docs/adr/0006-task-state-and-merge-completion.md` (rounds)

## Context & Scope

In scope:
1. **Strict JSON.** `just validate-json` accepts comments and trailing commas in every `.json` file, so an invalid `.claude/settings.json` passes the gate although it holds deny rules. `scripts/validate-jsonc.js` decides by path:
   * comments and trailing commas are allowed in `*.jsonc`, `devcontainer.json`, `.devcontainer.json`, everything under `.vscode/`, `tsconfig*.json` and `jsconfig*.json`;
   * every other file must be plain JSON. The error names the file and, if it would be valid with comments, says so.
2. **Round matching.** `scripts/task-workflow.sh` searches the whole worklog for `Worker (Round N/3)` and `Reviewer (Round N/3)`, so a note that mentions round 2 blocks the real round 2. Match only at the start of a line, with the colon that follows in a real entry. Existing worklogs must still work.
3. **`brainstorm-spec`** reminds the agent to work on a `plan/<slug>` branch, never on `main`, before it writes a spec or an ADR.
4. **`explainer/index.html`,** the devcontainer diagram: `post-create.sh` also runs `git-identity.sh`; `agent-container-init` doesn't only seed missing defaults but adds the managed `agy` deny rules on every start; the `containerEnv` node names `CLAUDE_CONFIG_DIR` and `HERDR_WORKSPACE` (`AGENTIC_WORK_CONTAINER` comes from the image).
5. **`.github/dependabot.yml`:** the comment on manual pins also names `hadolint` and `bats`.
6. **`scripts/build-base-image.sh`:** `--no-cache`, like `-NoCache` in the PowerShell script, and exit 2 for a second version argument, which silently replaces the first today.

Out of scope:
* `.github/workflows/`: the agents' token can't push changes there (ADR-0012).

## Acceptance Criteria

* [ ] A comment or a trailing comma in `.claude/settings.json` or `package.json` fails, and passes in each of the names listed above, also in subfolders.
* [ ] All tracked files of the template pass.
* [ ] A round 1 note that contains `Worker (Round 2/3)` or `Reviewer (Round 1/3)` blocks neither the verdict nor the next handoff.
* [ ] A real second handoff or verdict for the same round is still refused.
* [ ] `build-base-image.sh` is tested with a stubbed `docker`: `--no-cache` reaches it, and two versions exit 2 without calling it.
* [ ] `just check-template` passes.

## Verification

* `bats tests/validate-jsonc.bats tests/task-workflow.bats tests/build-base-image.bats`
* `just check-template`
