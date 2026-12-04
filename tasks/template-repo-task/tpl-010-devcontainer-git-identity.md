---
id: "tpl-010"
title: "Give the devcontainer a persistent git identity and make the lifecycle recipes fail before changing task state"
status: completed
priority: medium
dependencies: ["tpl-004", "tpl-005", "tpl-006", "tpl-009"]
touches:
  - ".devcontainer/"
  - ".env.example"
  - "scripts/task-workflow.sh"
  - "tests/"
  - "README.md"
  - "docs/adr/"
  - "explainer/"
tags: ["template-maintenance", "workflow", "adr-0006", "adr-0010", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "After a devcontainer rebuild with VS Code's dev.containers.copyGitConfig set to false (or with the container attached via docker exec instead of VS Code), `git var GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT` succeed as dev in /workspaces/<project>, and `just handoff` / `just record-verdict` commit without any manual git config or GIT_* environment variables"
completed_at: 2026-12-04
---

# Give the Devcontainer a Persistent Git Identity; Make Recipes Fail Before Changing State

## Reference

* `tasks/template-repo-task/.worklogs/tpl-004.md` (`FOLLOW-UP:` devcontainer has no git identity)
* `docs/adr/0006-task-state-and-merge-completion.md` (Decision 6: deterministic handoff/verdict helpers)
* `docs/adr/0010-vscode-credential-forwarding.md` (Decision 2: `"dev.containers.copyGitConfig": false`, and attaching with `docker exec` instead of VS Code)

## Context & Scope

During tpl-004 the devcontainer had no `user.name` / `user.email` for `dev`, so `just handoff` and `just record-verdict` could not commit inside it. The commits were made by passing `GIT_AUTHOR_*` / `GIT_COMMITTER_*` per command, and the human later set `/home/dev/.gitconfig` by hand. That file is not on a persistent volume, so a rebuild loses it again. The gap is a direct consequence of ADR-0010: with `copyGitConfig` off, or when the container is attached with `docker exec` rather than VS Code, nothing brings the host identity in.

The same run exposed that the recipes change task state **before** they commit. When the commit failed, `just handoff` had already set `in-review` and logged `Worker (Round N/3)`. A rerun then refused ("round already handed off"), so the Worker had to restore `tasks/` by hand.

In scope:
* Provide a git identity for `dev` that survives rebuilds and needs no VS Code. It must carry **no credentials** (ADR-0010) and must not modify the bind-mounted host `.git/config` (ADR-0004/0009). Evaluate and pick one, for example:
  * identity variables in the optional project `.env`, documented in `.env.example`. Caveat: `runArgs --env-file` is commented out in `devcontainer.json` by default because `docker run --env-file` fails container start when `.env` is missing (it is gitignored, so fresh clones have none); this option only works if that stays optional;
  * `containerEnv` from `${localEnv:...}` host variables (check what happens when they are unset: git rejects an empty ident);
  * a global gitconfig kept on a per-project state volume (e.g. `GIT_CONFIG_GLOBAL` pointing into one), set up by `post-create.sh`.
  Record the choice in an ADR (or in the ADR that tpl-009 amends, if that is the natural home) when it is a durable tradeoff.
* In `scripts/task-workflow.sh`, check that both identities `git commit` needs resolve (`git var GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT`, so a partial `GIT_COMMITTER_*`-only environment cannot pass) in `handoff` and `record-verdict` **before** the gate and before any `taskmd set` / `taskmd worklog`, and fail with a clear message pointing at the chosen setup.
* Document the identity setup in `README.md` (Quick Start) next to the ADR-0010 host settings.

Out of scope:
* Forwarding any host credential, SSH agent, or signing key into the container.
* Changing who commits (Worker vs Reviewer) or any ADR-0006 lifecycle rule.

## Acceptance Criteria

- [ ] After a rebuild, with VS Code's gitconfig copy disabled or without VS Code attached, `dev` has a working git identity and the recipes commit without manual steps.
- [ ] No credential or credential helper reaches the container through the chosen mechanism, and the host `.git/config` is unchanged.
- [ ] With no identity configured, `just handoff` and `just record-verdict` fail before changing any task state (status, tags and worklog untouched), covered by `bats` tests alongside tpl-005's `task-workflow.sh` suite.
- [ ] `README.md` and `.env.example` (or the chosen mechanism's docs) explain the setup; the decision is recorded in an ADR if it is a durable tradeoff.

## Verification

```bash
bats tests/
just check-template
```
