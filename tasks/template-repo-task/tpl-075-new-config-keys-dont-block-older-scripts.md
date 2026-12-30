---
id: "tpl-075"
title: "A new key in .agenticwork.json no longer blocks syncing, and older branches say what to do"
status: completed
priority: high
dependencies: ["tpl-063"]
touches:
  - "scripts/agent-config.sh"
  - "scripts/agent-github.sh"
  - "scripts/agent-flow.sh"
  - "scripts/agent-pr.sh"
  - "scripts/task-workflow.sh"
  - "tests/agent-config.bats"
  - "tests/agent-github.bats"
  - "tests/agent-flow.bats"
  - "tests/agent-pr*.bats"
  - "tests/task-workflow.bats"
  - "tests/herdr-start.bats"
  - "tests/test_helper.bash"
  - "tests/stub-gh.bash"
  - "README.md"
  - "explainer/index.html"
  - "docs/specs/0003-project-configuration.md"
tags: ["template-maintenance", "project-config", "agent-prs", "approved"]
verify:
  - type: bash
    run: "bats tests/agent-config.bats tests/agent-github.bats tests/agent-flow.bats tests/agent-pr*.bats tests/task-workflow.bats tests/herdr-start.bats"
completed_at: 2026-12-30
---

# New Settings and Older Scripts

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.1, §4.2
* `docs/adr/0014-project-configuration.md` Decision 1
* Follow-up in the worklog of `tpl-063`

## Context & Scope

The recipes read `.agenticwork.json` from `origin/main`, but with the scripts of the checkout they run in. The reader rejects unknown keys, so a merged PR that adds a key stops every older copy of the scripts with `unknown key`. Seen with `github.tier` (PR #95), and reproduced with a test:
* **`just pick`** syncs `main` after loading the old reader, and fails once.
* **`just cleanup-merged`** in a main checkout that isn't synced yet fails until `just sync-main` ran.
* **`just sync-main` in a private repository** fails as soon as `origin/main` was fetched by something else, such as an editor: it needs the token, for that the tier, and for that the settings. No recipe gets out of this.
* **A task branch from before the merge** can't run `just pr-status`, `just publish`, `just reopen` or `just verify`. In an outdated main checkout, `just herdr-start` and `just herdr-add-worker` fail as well.

In scope:
* **Fetching for a sync** reads the tier from `origin/main`, as today. Only if those settings are rejected, the reader on `origin/main` differs from the one that runs, and local `main` exists, it takes the tier from local `main`, whose settings match the scripts of the main checkout. If the rejected settings say `github.tier: 0`, that still counts: the fallback never loads a token that `main` has just forbidden. A missing local `main` never means the default tier.
* **`pick`** continues with the new scripts if its sync changed them, once, with the same arguments. It starts the script of the main checkout, not its own copy, because it also runs from other worktrees, and only if `main` is checked out there; otherwise it stops with the hint below.
* **Everywhere else** the error stays an error. If the reader on `origin/main` differs from the one that runs, the message adds the cause and the way out: `just sync-main` in the main checkout; on a branch, the synced main checkout's copy of the scripts. This check sits in `scripts/agent-config.sh`, so every caller gets it, `just verify` and `herdr-start` included. `agent-pr.sh` and `task-workflow.sh` add their exact command to copy. `just verify` has no script of its own: on a branch its way out is an explicit limit, `just verify <id> <seconds>`, which doesn't read the settings.

The reader stays strict: an unknown key is never ignored, and no default replaces a value that can't be read (ADR-0014). A typo on `main` with up-to-date scripts gives the same error as today, without the hint.

Out of scope:
* Changing the format or `version`.

## Acceptance Criteria

* [x] With an unknown key on an already fetched `origin/main`, `sync-main` succeeds in a public and in a private repository.
* [x] `pick` succeeds in the run that brings the new key and a reader that knows it, and restarts at most once.
* [x] A sync loads no token if `origin/main` says tier 0, whatever local `main` says, also without a local `main` and also if the same commit adds an unknown key.
* [x] `cleanup-merged` in an outdated main checkout, and `pr-status`, `reopen` and `verify` on an older branch, exit 1, change nothing, and print the matching way out. Following it works.
* [x] An unknown key with up-to-date scripts gives today's error without the hint.
* [x] `just check-template` passes.

## Verification

* The bats files in the `verify` block
* `just check-template`
