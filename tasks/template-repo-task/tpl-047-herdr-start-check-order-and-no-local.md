---
id: "tpl-047"
title: "herdr-start: order of the checks, missing workspace ID and tests for the credential self-test; review-task finds every task"
status: completed
priority: low
dependencies: ["tpl-044"]
touches:
  - "scripts/herdr-start.sh"
  - "tests/herdr-start.bats"
  - ".agents/skills/review-task/SKILL.md"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "herdr", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats"
  - type: bash
    run: "grep -q 'git clone --no-local' .agents/skills/review-task/SKILL.md"
completed_at: 2026-12-29
---

# Duplicate-Workspace Check and the Reviewer's Clone

## Reference

* The three `FOLLOW-UP:` entries in `tpl-002`'s worklog
* `tasks/template-repo-task/tpl-044-herdr-add-worker-recipe.md`: changes the same script and skill first

## Context & Scope

In scope:
* **Order:** `scripts/herdr-start.sh` creates or fetches `REVIEW_CLONE` before it checks whether the project's workspace already exists. A second start that is refused therefore still runs `git fetch --prune` in a clone the Reviewer may be using. Move the whole block (clone, fetch, skills link, warning about a repository without commits) after the check and before `herdr workspace create`. If the clone then fails, a Herdr server may be left running without a workspace; that's fine, because the next start reuses it.
* **Missing ID:** the lookup joins the `workspace_id`s of the workspaces with the project's label. If Herdr leaves the field out, `[null] | join(" ")` gives an empty string with exit code 0, which means "no such workspace", and a second set of agents starts. Use `(.workspace_id // error("missing workspace_id"))`, so the existing "Could not parse" error stops the start. If `tpl-044` looks up the workspace separately, it gets the same treatment.
* **Tests for the credential self-test:** nothing tests `credential_forwarding_selftest` (ADR-0010). With the call removed, all of `tests/herdr-start.bats` still passes. Cover the cases in the acceptance criteria with a stubbed credential helper. Change the script only if a test finds a fault.
* **`review-task` skill:**
  * The fallback `git clone` for a missing clone gets `--no-local`, like the script. Without it, cloning from a Docker Desktop bind mount can fail with "dubious ownership". It also recreates the clone's `.claude/skills` link, as `prepare_reviewer_clone` does.
  * `cat "$TASKS"/<id>-*.md` finds no task in a subfolder, such as every `tpl-*` task. Use `find "$TASKS" -name '<id>-*.md' -exec cat {} +`. `taskmd get` is no replacement: it leaves out `touches` and `verify`, which the Reviewer needs, and by default it may pick a similar ID and merges the state of other worktrees.

Out of scope:
* Workspaces without a label, and any other change to how panes are found.

## Acceptance Criteria

* [ ] A start that is refused because the workspace exists creates no Reviewer clone, and leaves an existing one unchanged: a commit made in the project since the last start isn't fetched.
* [ ] A workspace with the project's label but without `workspace_id` stops the start with an error, and no workspace or pane is created.
* [ ] A workspace of another project without `workspace_id` doesn't stop the start.
* [ ] A first start still creates the clone, and the Reviewer's pane starts in it.
* [ ] A credential helper that returns a password stops the start before any server or pane is created, and the password appears nowhere in the output.
* [ ] A helper that hangs stops the start too (exit codes 124 and 137 of `timeout`), without the test waiting for the real 20 seconds.
* [ ] A legitimate `GH_TOKEN` alone doesn't stop the start.
* [ ] The tests fail when the call of the self-test is removed.
* [ ] The fallback in `review-task` uses `--no-local` and recreates the skills link.
* [ ] The command in `review-task` prints the whole file of a `tpl-*` task, frontmatter included, from the given tree.
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats`
* `just check-template`
