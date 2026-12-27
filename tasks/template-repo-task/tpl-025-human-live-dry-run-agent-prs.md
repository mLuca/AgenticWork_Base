---
id: "tpl-025"
title: "Human gate: live end-to-end run of a pair from pick to ready PR, merge, and cleanup"
status: completed
priority: medium
dependencies: ["tpl-023", "tpl-024"]
touches: []
tags: ["template-maintenance", "agent-prs", "human"]
verify:
  - type: assert
    check: "One pair took a template task from `just pick` to a ready-for-review PR with no human step; after the merge, `just cleanup-merged` left only main locally, on origin and in the Reviewer clone; deleting a base-image tag through the recipe credential helper was rejected; `gh pr merge` was denied by the agent CLI settings"
completed_at: 2026-12-27
---

# Human Gate: Live End-to-End Run

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §7, §8 (live dry run)
* `docs/adr/0012-agent-published-draft-prs.md`

## Context & Scope

Steps (in the devcontainer, after `tpl-023` and `tpl-024` merge and the host ran `git pull --ff-only`):
1. `just herdr-start`; tell the Worker to follow `work-task` with `just pick`.
2. Watch the pair go through pick, worktree, claim, review, `complete`, `publish` (draft PR) and `pr-status` (ready on green). Note any step that needed you.
3. Review and merge the PR on GitHub.
4. Let the Worker run `just cleanup-merged`; confirm only `main` remains locally, on `origin`, and in the Reviewer clone, and that no worktree is left.
5. Confirm protections from the container:
   * deleting `base-image/v0.2.2` through the recipe credential helper is rejected by the tag ruleset;
   * `gh pr merge` is denied by the agent CLI settings.
6. Log anything that needed a human step as a follow-up for the Captain.

## Acceptance Criteria

* [ ] The `verify` assertion holds.
* [ ] Any gap found is recorded as a `FOLLOW-UP:` in this task's worklog.

## Verification

* The PR's timeline, `git branch -a`, `git worktree list`, and the rejected tag deletion.
