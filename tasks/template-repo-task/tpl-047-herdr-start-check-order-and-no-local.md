---
id: "tpl-047"
title: "herdr-start leaves the Reviewer's clone alone when it refuses, and fails closed on a missing workspace ID"
status: pending
priority: low
dependencies: ["tpl-044"]
touches:
  - "scripts/herdr-start.sh"
  - "tests/herdr-start.bats"
  - ".agents/skills/review-task/SKILL.md"
tags: ["template-maintenance", "herdr"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats"
  - type: bash
    run: "grep -q 'git clone --no-local' .agents/skills/review-task/SKILL.md"
---

# Duplicate-Workspace Check and the Reviewer's Clone

## Reference

* The three `FOLLOW-UP:` entries in `tpl-002`'s worklog
* `tasks/template-repo-task/tpl-044-herdr-add-worker-recipe.md`: changes the same script and skill first

## Context & Scope

In scope:
* **Order:** `scripts/herdr-start.sh` creates or fetches `REVIEW_CLONE` before it checks whether the project's workspace already exists. A second start that is refused therefore still runs `git fetch --prune` in a clone the Reviewer may be using. Move the whole block (clone, fetch, skills link, warning about a repository without commits) after the check and before `herdr workspace create`. If the clone then fails, a Herdr server may be left running without a workspace; that's fine, because the next start reuses it.
* **Missing ID:** the lookup joins the `workspace_id`s of the workspaces with the project's label. If Herdr leaves the field out, `[null] | join(" ")` gives an empty string with exit code 0, which means "no such workspace", and a second set of agents starts. Use `(.workspace_id // error("missing workspace_id"))`, so the existing "Could not parse" error stops the start. If `tpl-044` looks up the workspace separately, it gets the same treatment.
* **`review-task` skill:** the fallback `git clone` for a missing clone gets `--no-local`, like the script. Without it, cloning from a Docker Desktop bind mount can fail with "dubious ownership".

Out of scope:
* Workspaces without a label, and any other change to how panes are found.

## Acceptance Criteria

* [ ] A start that is refused because the workspace exists creates no Reviewer clone, and leaves an existing one unchanged: a commit made in the project since the last start isn't fetched.
* [ ] A workspace with the project's label but without `workspace_id` stops the start with an error, and no workspace or pane is created.
* [ ] A workspace of another project without `workspace_id` doesn't stop the start.
* [ ] A first start still creates the clone, and the Reviewer's pane starts in it.
* [ ] The fallback in `review-task` uses `--no-local`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats`
* `just check-template`
