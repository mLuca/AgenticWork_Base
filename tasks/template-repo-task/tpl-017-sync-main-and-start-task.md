---
id: "tpl-017"
title: "Add just sync-main and just start-task (container-side main fast-forward and per-task worktrees)"
status: completed
priority: high
dependencies: ["tpl-016"]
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
completed_at: 2026-12-24
---

# `just sync-main` and `just start-task`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.3 (`sync-main`, `start-task`), §4.4 step 2 (every Worker in its own worktree), §5, §8
* `docs/adr/0012-agent-published-draft-prs.md` Decisions 5 and 7

## Context & Scope

Today the human fast-forwards `main` on the host and creates each worktree and its `.claude/skills` link by hand. These two recipes move that into the container.

In scope:
* `scripts/agent-flow.sh` with subcommands `sync-main` and `start-task`, sourcing `scripts/agent-github.sh` (`tpl-016`) for exit codes and, on a private remote, the token. `pick` (`tpl-018`) and `cleanup-merged` (`tpl-021`) are added to this script later.
* `justfile` recipes `sync-main` and `start-task id base=""`.
* **`sync-main`:** `git fetch --prune origin`, then fast-forward `main`:
  * if `main` is checked out in any worktree (`git worktree list --porcelain`), require no staged or unstaged changes to tracked files there (name them if any), then `git -C <that worktree> merge --ff-only origin/main`;
  * otherwise `git fetch origin main:main`;
  * refuse on divergence; never create a commit on `main`.
* **`start-task <id> [<base>]`:** run `sync-main`, read the task's title from its file (`taskmd`) to build `task/<id>-<slug>`, and create `.worktrees/task-<id>` from `main`, or from `<base>` when given.
  * Existing worktree on that branch: reuse it. Branch exists without a worktree: attach one. Branch checked out elsewhere: refuse.
  * Link `<worktree>/.claude/skills -> ../.agents/skills` with the same non-fatal warning as `base-image/agent-container-init.sh` (Windows hosts without Developer Mode).
  * Print the worktree path as the last line. Claiming stays in `work-task`.

Out of scope:
* Changing the skills that will call these recipes: `tpl-024`.

## Acceptance Criteria

* [ ] `just sync-main` fast-forwards `main` whether it is checked out in the main checkout, in another worktree, or nowhere; refuses on divergence and on tracked changes, naming the files.
* [ ] `just start-task <id> [<base>]` creates, reuses or attaches the worktree as specified, refuses a branch checked out elsewhere, and survives a failing skills link with a warning.
* [ ] Both recipes are idempotent and never commit.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-flow.bats` (temp repos with a bare `origin`: the three `main` locations, divergence, dirty tracked file, untracked file allowed, explicit base, reuse, attach, refusal, non-fatal link failure)
* `just check-template`
