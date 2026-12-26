---
id: "tpl-019"
title: "Add just publish (verified push and draft PR) and just close-superseded"
status: completed
priority: high
dependencies: ["tpl-016"]
touches:
  - "scripts/agent-pr.sh"
  - "tests/agent-pr.bats"
  - "justfile"
tags: ["template-maintenance", "agent-prs", "github", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-pr.bats"
completed_at: 2026-12-26
---

# `just publish` and `just close-superseded`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.2, §4.3 (`publish`, `close-superseded`), §4.5, §4.7 (Gate changes), §5, §8
* `docs/adr/0012-agent-published-draft-prs.md` Decisions 1, 2, 4 and 8

## Context & Scope

In scope:
* `scripts/agent-pr.sh` with subcommands `publish` and `close-superseded`, sourcing `scripts/agent-github.sh` (`tpl-016`); `justfile` recipes `publish id=""` and `close-superseded id pr`. `pr-status` is added to this script by `tpl-020`.
* **`publish [<id>]`** checks, in order: branch is `task/*`, `plan/*` or `fix/*` (refuse `main`/`master`); for task branches the task is `completed` with `approved`; clean tree; token available; HTTPS `origin`; §4.2 rules verified; the gate (`just check-template` when `.agentic-template` exists, else `just check`) passes freshly. Any failed precondition prints why; a missing token or unverified rules print the Tier 0 host commands and exit 3.
* Then push with the library's push helper (`-u origin <branch>`, never `--force`), and open a **draft** PR, or reuse the **open** PR for the branch (`gh pr list --head <branch> --state open`); a closed PR is never reused.
  * Title: the task title; for `plan/*` and `fix/*` without an id, the subject of the branch's first commit after `main`.
  * Body: links to the task file and its spec, a summary of the worklog's review rounds, and a **Gate changes** section listing changed files (versus `origin/main`) under `justfile`, `template.just`, `scripts/`, `tests/`, `.github/`, `.githooks/`, `.agents/` and `.claude/settings.json`, or "none".
  * On reuse, rewrite the body with `gh pr edit` so it matches the pushed head.
  * Workflow-file rejection: print "needs host push (workflow files changed)" and exit 3.
  * Print exactly one envelope line: `[PR:OPENED] task=<id> branch=<b> pr=<url>`.
  * Never write or commit task state.
* **`close-superseded <id> <pr>`**: close PR `<pr>` with a comment pointing at the task's PR, only if the task file mentions that PR number (`#<pr>` or its URL); otherwise refuse.

Out of scope:
* `pr-status` and `reopen`: `tpl-020`.

## Acceptance Criteria

* [ ] `just publish` refuses on each failed precondition, exits 3 without a token or without verified rules, and refuses an SSH `origin`.
* [ ] It never pushes `main`, never force-pushes, never commits task state, and never reuses a closed PR.
* [ ] PR title, body, Gate changes section and envelope match the spec; the body is refreshed on reuse.
* [ ] `just close-superseded` closes only a PR the task file names.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-pr.bats` (temp repos with a bare `origin` and `tests/stub-gh.bash`: every refusal, push arguments without `--force`, new vs reused open PR vs closed PR, body refresh, title fallback, Gate changes content, workflow rejection, no commit after completion, close-superseded allowed and refused)
* `just check-template`
