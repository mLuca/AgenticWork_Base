---
id: "tpl-075"
title: "A new key in .agenticwork.json no longer blocks syncing, and older branches say what to do"
status: pending
priority: high
dependencies: ["tpl-063"]
touches:
  - "scripts/agent-config.sh"
  - "scripts/agent-github.sh"
  - "scripts/agent-flow.sh"
  - "scripts/agent-pr.sh"
  - "tests/agent-config.bats"
  - "tests/agent-github.bats"
  - "tests/agent-flow.bats"
  - "tests/agent-pr.bats"
tags: ["template-maintenance", "project-config", "agent-prs"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-config.bats tests/agent-github.bats tests/agent-flow.bats tests/agent-pr.bats"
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
* **A task branch from before the merge** can't run `just pr-status`, nor any other recipe that reads the settings.

In scope:
* **Fetching for a sync** takes the tier from local `main`, whose settings match the scripts of the main checkout. Tier 0 still never loads the token.
* **`pick`** continues with the new scripts if its sync changed them, once, with the same arguments.
* **Everywhere else** the error stays an error. If the reader on `origin/main` differs from the one that runs, the message adds the cause and the way out: `just sync-main` in the main checkout; on a branch, the same script of the synced main checkout, as a command to copy.

The reader stays strict: an unknown key is never ignored, and no default replaces a value that can't be read (ADR-0014). A typo on `main` with up-to-date scripts gives the same error as today, without the hint.

Out of scope:
* Changing the format or `version`.

## Acceptance Criteria

* [ ] With an unknown key on an already fetched `origin/main`, `sync-main` succeeds in a public and in a private repository.
* [ ] `pick` succeeds in the run that brings the new key and a reader that knows it, and restarts at most once.
* [ ] With tier 0 on local `main`, a sync loads no token.
* [ ] `cleanup-merged` in an outdated main checkout, and `pr-status` on an older branch, exit 1, change nothing, and print the matching way out. Following it works.
* [ ] An unknown key with up-to-date scripts gives today's error without the hint.
* [ ] `just check-template` passes.

## Verification

* The bats files in the `verify` block
* `just check-template`
