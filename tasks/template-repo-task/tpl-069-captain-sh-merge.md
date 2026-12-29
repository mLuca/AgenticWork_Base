---
id: "tpl-069"
title: "captain.sh merge: merge a reviewed commit under fixed conditions, or change nothing"
status: pending
priority: medium
dependencies: ["tpl-068"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
tags: ["template-maintenance", "host-modes", "github"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/captain.bats"
---

# The Only Way a Captain Merges

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.5, §5
* `docs/adr/0015-host-assistant-modes.md` Decision 4

## Context & Scope

In scope: `merge <pr> <sha> --key <key> [--reviewer <name>] [--repairs-main] --review "<text>"`.
* **All seven conditions of spec §4.5** are checked before anything is written. A failed one exits 2 and names it; an answer from GitHub that can't be read is exit 1. Nothing is assumed to be fine.
* **From commits, not from GitHub's file list:** fetch `refs/pull/<pr>/head` into the clone, require that it is `<sha>`, and compare `origin/main...<sha>` with `--literal-pathspecs`, `--name-only` and `--no-renames`. The protected paths are one list in the script.
* **Task state at `<sha>`:** read `status` and `tags` with the frontmatter parser that `just check-task-approvals` uses. A PR that turns a task tagged `human` into `completed` is refused, whatever its branch is.
* **Agents' PR:** an approving review pinned to `<sha>`, then the merge without a bypass. If the merge fails, dismiss that approval; that it is void already is not another error. Report the reason of the failed merge.
* **PR by the login's own account:** a comment review, then the merge through the admin bypass. `--reviewer` is always required here.
* **Method:** the first of merge, squash and rebase allowed by the rulesets of `main` and by the repository settings.
* **The review text** of spec §4.5, including that a Captain wrote it.

Settle two details of GitHub's API first, from its documentation: which call merges with an expected head and the bypass, and how a review is pinned to a commit. `tpl-072` proves both live. Note the sources in the worklog.

Out of scope:
* Merging in Buddy mode, from the container, or with auto-merge.

## Acceptance Criteria

* [ ] For each condition, and for each protected path, one test shows the refusal and that the stubbed `gh` recorded no write.
* [ ] A renamed protected file, and a PR with more than 100 files, are caught.
* [ ] A head that moves before the review, or between review and merge, leads to no merge.
* [ ] The bypass is used only for a PR by the login's own account, and never with a missing, running or failed required check.
* [ ] `--repairs-main` skips only the check of `main`.
* [ ] `--review` text with quotes, `$`, backticks and line breaks arrives unchanged.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats`, with `gh` stubbed and a local repository as GitHub
* `just check-template`
