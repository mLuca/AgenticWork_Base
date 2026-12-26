---
id: "tpl-020"
title: "Add just pr-status (head-SHA-aware CI watch, ready on green) and just reopen (next round or block)"
status: completed
priority: high
dependencies: ["tpl-019"]
touches:
  - "scripts/agent-pr.sh"
  - "scripts/task-workflow.sh"
  - "tests/agent-pr.bats"
  - "tests/task-workflow.bats"
  - "justfile"
tags: ["template-maintenance", "agent-prs", "github", "ci", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-pr.bats tests/task-workflow.bats"
completed_at: 2026-12-26
---

# `just pr-status` and `just reopen`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.3 (`pr-status`, `reopen`), §4.4 steps 4–7, §4.10, §5, §7, §8
* `docs/adr/0012-agent-published-draft-prs.md` Decisions 4 and 9
* `docs/adr/0006-task-state-and-merge-completion.md` (3-round circuit breaker), `docs/adr/0011-persistent-git-identity-volume.md` (`require_git_identity`)

## Context & Scope

In scope:
* **`pr-status [<id>] [<minutes>]`** in `scripts/agent-pr.sh`, with a `justfile` recipe. Refuses on `main`/`master`.
  * Poll `gh pr view --json headRefOid,statusCheckRollup,mergeable` every 30 s (interval overridable for tests). Wait up to 3 minutes for checks whose commit is the local `HEAD`; ignore results for any other SHA. Default timeout 50 minutes.
  * `mergeable: UNKNOWN` keeps polling. `CONFLICTING` → `[PR:CONFLICT]`, checked before green.
  * `[CI:GREEN]` only when `headRefOid` equals local `HEAD`, every required check name from the branch rules (`scripts/agent-github.sh`) is present for that commit, all checks passed or were skipped, and `mergeable` is `MERGEABLE`; then `gh pr ready`.
  * `[CI:RED] failed=<names>` plus the tail of `gh run view --log-failed` for each failed run.
  * `[CI:TIMEOUT]`, including "no checks started", leaving the PR a draft.
  * Print review comments and change requests by the repository owner's login only; count, don't show, others (§4.10).
  * Without a token: Tier 0 host commands, exit 3.
* **`reopen <id> "<reason>"`** in `scripts/task-workflow.sh` (it changes task state), with a `justfile` recipe. Refuses on `main`/`master`; runs `require_git_identity` first; reads the last handed-off round `N` from the worklog (`Worker (Round N/3)`).
  * `N` < 3: set `in-progress`, remove `approved`, log the reason, commit `tasks/`; if the PR is ready, `gh pr ready --undo`; print `[TASK:REOPENED] task=<id> next_round=<N+1>`.
  * `N` = 3: set `blocked`, remove `approved`, log, commit, push (library push helper, fast-forward only), convert the PR to a draft, comment the reason, print `[ESCALATE:BLOCKED]`. If the push fails (Tier 0 or workflow files), keep the commit, print the host push and comment commands, exit 3.
  * The GitHub steps use `scripts/agent-github.sh`; without a token the local state change still happens and the GitHub steps are printed for the host.

Out of scope:
* Changing `handoff`, `verdict` or `record-verdict`.

## Acceptance Criteria

* [ ] `just pr-status` reports only on the PR's current head, survives the post-push startup window, is never green with a missing required check or `UNKNOWN` mergeability, reports conflicts before green, and marks the PR ready only on green.
* [ ] Red output includes failed check names and log tails; comments by other accounts are not shown.
* [ ] `just reopen` moves rounds 1–2 back to `in-progress` with the PR back to a draft, and round 3 to `blocked` with a push and a comment; a failed push keeps the commit and exits 3.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-pr.bats tests/task-workflow.bats` (stubbed `gh` sequences: older-SHA checks ignored, late-registering required check, UNKNOWN then MERGEABLE, conflict with passing checks, red with logs, timeout and no-checks, ready only on green, owner vs other comments; reopen at rounds 1, 2 and 3, identity precheck, failed push)
* `just check-template`
