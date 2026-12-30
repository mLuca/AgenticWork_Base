---
id: "tpl-065"
title: "Human gate: switch the template to the approval gate and prove it live"
status: completed
priority: high
dependencies: ["tpl-059", "tpl-064"]
touches: []
tags: ["template-maintenance", "approval-gate", "human"]
verify:
  - type: assert
    check: "main declares merge_gate approval and has the approval and tag creation rulesets with exactly the expected bypass lists; with the token of mLuca-Agents, a merge without approval, a merge after a push that followed the approval, and creating a v* and a base-image/v* tag were all refused; an approved agent PR and a PR by mLuca were merged; setup-github deleted the approval ruleset only with --yes and created it again"
completed_at: 2026-12-30
---

# Human Gate: The Approval Gate, Live

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.4, §7 (Phase 2), §8 (Phase 2, live run)
* `docs/specs/0003-project-configuration.md` §4.4 ("Defaults")

## Context & Scope

On the host, use your own `gh` login except where a step names the agents' token. Agents don't run steps 3 to 5: their rules forbid `gh`, merging and tags.

1. **Switch:** a Worker publishes a `fix/*` PR that sets `github.merge_gate` to `approval` in `.agenticwork.json`, together with the test that pins the repository's own values. Its body lists both files under **Gate changes**. Merge it.
2. **Apply,** in this order:
   * let a Worker sync `main` and prepare a `fix/*` branch with a small change worth keeping, for step 3; its `just publish` must exit 3 and name `setup-github`, because the ruleset is still missing;
   * on the host: `git pull --ff-only`, `bash scripts/setup-github.sh --dry-run`, then the same without `--dry-run`. The read-back confirms the bypass lists, and with them the role id 5.
3. **An agent's PR:** the Worker publishes that `fix/*` branch as `mLuca-Agents`. A `task/*` branch doesn't work here, because a second commit would need `just reopen`. Once it is green:
   * a merge with the agents' token is refused, because the approval is missing;
   * approve it, let the Worker commit something more and run `just publish` again, and wait for green: the approval is gone, and a merge with the agents' token is refused again;
   * approve again and merge as `mLuca`.
4. **Your own PR,** for example the one that completes this task: it can't be merged while a required check is red or running, and merges through the bypass once all are green.
5. **Tags,** with the agents' token: creating `v0.0.0-gate-test` and `base-image/v0.0.0-gate-test` is refused. Do this only after step 2 reported the `Tag creation` ruleset as active: a tag that does get created can't be deleted without switching a ruleset off first.
6. Exercise the operations that `tpl-059` listed as not exercised. A commit that fails a check gives the log of a failed run. GitHub deletes merged branches itself, so for the remote deletion restore a merged `fix/*` branch on its PR page and run `just cleanup-merged` while the local branch still exists.
7. **Switching back,** the one deletion that `setup-github` can do. Only while no agent works and no agent PR is open, because `main` has no approval rule for a moment:
   * in the host checkout, change `merge_gate` to `human` in `.agenticwork.json`, without committing it;
   * `bash scripts/setup-github.sh` names the approval ruleset and keeps it; with `--yes` it deletes that ruleset and no other;
   * `git restore .agenticwork.json`, then `bash scripts/setup-github.sh` creates it again. Check on the Rules page that it is active before any agent goes on.

Pass the agents' token only to the one command that needs it, and keep it out of the shell history and out of agents' panes.

## Acceptance Criteria

* [x] The `verify` assertion holds.
* [x] The worklog has the PR links and GitHub's message for each refusal, without the token.
* [x] Gaps are recorded as `FOLLOW-UP:` in this task's worklog.

## Verification

* The PRs' timelines, the repository's Rules page, and the refusals quoted in the worklog.
