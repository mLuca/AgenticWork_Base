---
id: "tpl-070"
title: "captain.sh merge: review and merge exactly the checked commit, or leave no approval behind"
status: pending
priority: medium
dependencies: ["tpl-069"]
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

* `docs/specs/0004-host-assistant-modes.md` §4.5 ("Then it merges"), §4.7, §5
* `docs/adr/0015-host-assistant-modes.md` Decision 4

## Context & Scope

In scope: `merge <pr> <sha> --key <key> [--reviewer <name>] [--repairs-main] --review "<text>"`. It runs the checks of `check-pr` itself, in the same call, and goes on only if they pass.
* **Agents' PR:** an approving review pinned to `<sha>`, then the merge without a bypass. If the merge fails, dismiss that approval and report the reason of the failed merge. That the approval is void already (HTTP 422) is not another error.
* **PR by the login's own account:** a comment review, then the merge through the admin bypass.
* Every merge names `<sha>` as the expected head.
* **The review text** of spec §4.5: `--review`, the reviewer, the scope, `<sha>`, the gate changes, and that a Captain wrote it.

Settle two details of GitHub's API first, from its documentation: which call merges with an expected head and the bypass, and how a review is pinned to a commit. Note the sources in the worklog; `tpl-073` proves both live.

Out of scope:
* Merging in Buddy mode, from the container, or with auto-merge.

## Acceptance Criteria

* [ ] If a check fails, the stubbed `gh` records no write.
* [ ] A head that moves before the review, or between review and merge, leads to no merge, and no approval by the script stays valid.
* [ ] The bypass is used only for a PR by the login's own account.
* [ ] A test compares the whole review text; quotes, `$`, backticks and line breaks in `--review` arrive unchanged.
* [ ] An empty `--review` is refused.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats`, with `gh` stubbed and a local repository as GitHub
* `just check-template`
