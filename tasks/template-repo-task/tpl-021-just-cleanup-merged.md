---
id: "tpl-021"
title: "Add just cleanup-merged (SHA-checked removal of merged branches, worktrees and Reviewer-clone refs)"
status: completed
priority: high
dependencies: ["tpl-018"]
touches:
  - "scripts/agent-flow.sh"
  - "tests/agent-flow.bats"
  - "justfile"
tags: ["template-maintenance", "agent-prs", "worktrees", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-flow.bats"
completed_at: 2026-12-26
---

# `just cleanup-merged`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.3 (`cleanup-merged`), §4.6 (Tier 0 ancestry mode), §5, §7, §8
* `docs/adr/0012-agent-published-draft-prs.md` Decision 7

## Context & Scope

In scope:
* `cleanup-merged` subcommand in `scripts/agent-flow.sh` and a `justfile` recipe. It runs inside the container (worktrees record container paths).
* For each local `task/*`, `plan/*` and `fix/*` branch, act only when GitHub reports a **merged** PR whose `headRefOid` equals the local tip and no open PR exists for the branch. Then:
  * `git worktree remove` (never `--force`); keep and report a dirty worktree or the one containing the caller's current directory;
  * `git branch -D`;
  * delete the remote branch only if it still exists at that same SHA (library push helper with `--delete`);
  * `git fetch --prune` in the Reviewer clone (`$REVIEW_CLONE` when set, else the path `scripts/herdr-start.sh` uses) and delete its local branches whose upstream is gone;
  * `git worktree prune`.
* Skip with a warning a branch whose tip differs from the merged PR's head. List and keep branches whose PR is open, closed-unmerged or missing.
* Tier 0 (no token): remove only branches contained in `origin/main` (`git merge-base --is-ancestor`), and list the rest for the human. It never fetches `origin` itself: the check uses `origin/main` as last fetched by `sync-main` or by the host's `git pull`, so it also works on a private repository without a token (spec 0001 §4.6).
* Print a summary: removed, kept (with reason), skipped.

Out of scope:
* Deleting anything on `main` or any tag.

## Acceptance Criteria

* [ ] A squash-merged branch is removed when its tip matches the merged PR's head; a reused branch name with new commits is skipped with a warning.
* [ ] Dirty worktrees and the caller's own worktree are kept; open and closed-unmerged PR branches are untouched.
* [ ] Stale Reviewer-clone branches are pruned.
* [ ] Tier 0 mode removes only ancestry-merged branches.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-flow.bats` (temp repos, a Reviewer clone and `tests/stub-gh.bash`: each case above)
* `just check-template`
