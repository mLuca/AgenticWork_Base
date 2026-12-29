---
id: "tpl-060"
title: "Add github.tier to .agenticwork.json as a ceiling for every recipe that uses GitHub"
status: pending
priority: high
dependencies: []
touches:
  - "scripts/agent-config.sh"
  - "scripts/agent-github.sh"
  - "scripts/agent-flow.sh"
  - "scripts/agent-pr.sh"
  - "scripts/task-workflow.sh"
  - ".agenticwork.json"
  - "README.md"
  - "tests/agent-config.bats"
  - "tests/agent-github.bats"
  - "tests/agent-flow.bats"
  - "tests/agent-pr.bats"
  - "tests/task-workflow.bats"
tags: ["template-maintenance", "approval-gate", "project-config", "agent-prs"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-config.bats tests/agent-github.bats tests/agent-flow.bats tests/agent-pr.bats tests/task-workflow.bats"
---

# `github.tier` as a Ceiling

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.1, §4.2, §4.3, §4.7 step 2, §5
* `docs/adr/0014-project-configuration.md` Decision 3
* `docs/adr/0005-github-token-tiers-and-pin-automation.md`

## Context & Scope

In scope:
* **Schema:** `github.tier` is `0`, `1` or `2`, default `2`. `github.merge_gate` stays an unknown key until `tpl-063`, so a project can't declare a protection that no recipe applies.
* **Tier 0:** `agh_load_token` never loads a token, neither from `.env` nor from the environment, and behaves as if there were none. The messages say that the project declares tier 0 instead of "no GH_TOKEN".
* **Tier 1:** reads work, every write returns 3 with the registered host commands. Decide this in the library, not in each recipe: `agh_push` is always a write, and `agh_gh` allows a short list of reading calls (`pr list`, `pr view`, `run view`, `api` without a method, field or input option) and treats everything else as a write.
* **`publish`** at tier 1 stops before it runs the gate, as it does without a token.
* **`pr-status`** at tier 1 on green: a draft PR can't be marked ready, so it says that CI is green, prints only `gh pr ready <branch>` for the host and exits 3. With `pr.ready_on_green: false`, or if the PR is ready already, it ends with `[CI:GREEN]` as today.
* **`cleanup-merged`** at tier 1 judges with GitHub, removes the local branches and exits 3 with the commands for the remote ones.
* **Tier 2** behaves exactly as today, and so does a project without the key.
* `.agenticwork.json` gets `"github": { "tier": 2 }`, and the settings table in `README.md` its row (`just check-docs-drift` compares the two).

The value comes from `main` as last synced, like every other key. An invalid config on `main` is an error (exit 1), never "tier 0" or "tier 2".

Out of scope:
* `setup-github` (`tpl-061`), the merge gate (`tpl-062`, `tpl-063`), and the docs beyond the table row (`tpl-064`).

## Acceptance Criteria

* [ ] The reader accepts `0`, `1` and `2`, rejects anything else naming `github.tier`, and still rejects `github.merge_gate`.
* [ ] With tier 0 and a token in `.env` and in the environment, no `gh` or `git` process gets it, and `publish`, `pr-status`, `reopen` and `close-superseded` exit 3 with the same host commands as without a token. `pick` works from the branches alone.
* [ ] With tier 1, `pick` counts open PRs and `pr-status` watches CI; `publish`, `reopen`, `close-superseded`, marking a PR ready and deleting a remote branch exit 3 with host commands, and the stubbed `gh` and `git` record no write.
* [ ] A `gh` call that isn't on the reading list counts as a write.
* [ ] A branch that changes the tier in its own copy changes nothing.
* [ ] The existing tests for tier 2 pass unchanged.
* [ ] `just check-template` passes.

## Verification

* The bats files in the `verify` block, with `gh` stubbed as in the existing tests
* `just check-template`
