---
id: "tpl-065"
title: "Human gate: switch the template to the approval gate and prove it live"
status: pending
priority: high
dependencies: ["tpl-059", "tpl-064"]
touches: []
tags: ["template-maintenance", "approval-gate", "human"]
verify:
  - type: assert
    check: "main declares merge_gate approval and has the approval and tag creation rulesets with exactly the expected bypass lists; with the token of mLuca-Agents, a merge without approval, a merge after a push that followed the approval, and creating a v* and a base-image/v* tag were all refused; an approved agent PR and a PR by mLuca were merged"
---

# Human Gate: The Approval Gate, Live

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.4, §7 (Phase 2), §8 (Phase 2, live run)
* `docs/specs/0003-project-configuration.md` §4.4 ("Defaults")

## Context & Scope

On the host, use your own `gh` login except where a step names the agents' token. Agents don't run steps 3 to 5: their rules forbid `gh`, merging and tags.

1. **Switch:** a Worker publishes a `fix/*` PR that sets `github.merge_gate` to `approval` in `.agenticwork.json`, together with the test that pins the repository's own values. Its body lists both files under **Gate changes**. Merge it.
2. **Apply:** `git pull --ff-only`, then `bash scripts/setup-github.sh --dry-run`, then without `--dry-run`. Until this is done, `just publish` exits 3 and names `setup-github`; check that once.
3. **An agent's PR,** published by `mLuca-Agents` and green:
   * a merge with the agents' token is refused, because the approval is missing;
   * approve it, let the agent push another commit, and wait for green: the approval is gone, and a merge with the agents' token is refused again;
   * approve again and merge as `mLuca`.
4. **Your own PR,** for example the one that completes this task: it can't be merged while a required check is red or running, and merges through the bypass once all are green.
5. **Tags,** with the agents' token: creating `v0.0.0-gate-test` and `base-image/v0.0.0-gate-test` is refused. Do this only after step 2 reported the `Tag creation` ruleset as active: a tag that does get created can't be deleted without switching a ruleset off first.
6. Exercise the operations that `tpl-059` listed as not exercised.

Pass the agents' token only to the one command that needs it, and keep it out of the shell history and out of agents' panes.

## Acceptance Criteria

* [ ] The `verify` assertion holds.
* [ ] The worklog has the PR links and GitHub's message for each refusal, without the token.
* [ ] Gaps are recorded as `FOLLOW-UP:` in this task's worklog.

## Verification

* The PRs' timelines, the repository's Rules page, and the refusals quoted in the worklog.
