---
id: "tpl-006"
title: "Sync README (ADR-0008 caveats and runbook) and explainer/index.html with drift check"
status: completed
priority: medium
dependencies: ["tpl-003", "tpl-004", "tpl-008"]
touches:
  - "README.md"
  - "explainer/"
  - "template.just"
  - "tests/"
tags: ["template-maintenance", "docs", "adr-0008", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-04
---

# Sync `README.md` and `explainer/index.html` with ADR-0006–0008 and Drift Check

## Reference

* `docs/adr/0008-outbound-network-egress-and-mitigations.md`
* `docs/reviews/2026-12-02-template-review.md` (Concept #1, #6; Structure #1)
* `tasks/template-repo-task/.worklogs/tpl-004.md` (`FOLLOW-UP:` recipes and the stale merge step in `README.md`)

## Context & Scope

In scope:
* Update `README.md`:
  * Add the honest ADR-0008 Pillar #1 caveats (unrestricted outbound network egress + bind-mounted `.git/config` & `.git/hooks/` host-execution warning) and link the incident runbook.
  * Document the ADR-0006 workflow (`plan/<slug>` PRs, `just active`, `just handoff`, `just verdict`, `just record-verdict <id> [complete]`, completion on branch merge, host `git pull --ff-only` in Tier 0, and Tier 0 local `just check` caveat), matching `AGENTS.md` §3 and `tasks/README.md` as updated by tpl-004.
  * Document the approved-tag guard: the `task-approvals` CI job and `just check-task-approvals` fail any change that sets `completed` without `approved`, with human-gate tasks exempt only when tagged `human` before the change.
  * Fix the stale merge step (`README.md` "Merge (Human Gate)", around line 90), which still tells the human to run `taskmd set <id> --status completed` after merging; under ADR-0006 the merge itself completes the task.
  * Document `just init-project` and `base-image/vX.Y.Z` Git tagging from ADR-0007.
  * Document the full ADR-0010 Decision 2 block in the Quick Start's authentication step: in VS Code **user** settings set `"dev.containers.gitCredentialHelperConfigLocation": "none"` and `"git.terminalAuthentication": false` (optionally `"dev.containers.copyGitConfig": false`), so VS Code does not forward the host's GitHub credentials into the container; and state ADR-0010's caveat that until IPC behavior is verified, the only certain boundary for autonomous runs is not attaching VS Code (attach with `docker exec -it <container> herdr`). Correct the `gh` isolation note, which currently says the container holds no token by default.
* Update `explainer/index.html` to reflect Ubuntu 26.04, current `base-image/VERSION`, and the ADR-0006/0007/0008 workflow & security model.
* Add a drift check in `template.just` (called by `just check-template`) verifying `explainer/index.html` matches `base-image/VERSION` and the Ubuntu version in `base-image/Dockerfile` (no stale `24.04` / `0.1.x` references).

Out of scope:
* Rewriting `explainer/index.html` into a build pipeline; keep it self-contained HTML.

## Acceptance Criteria

- [ ] `README.md` Pillar #1 clearly states both the network-egress and bind-mounted `.git/` caveats and links to ADR-0008's incident runbook.
- [ ] `README.md` describes the ADR-0006 lifecycle with all five recipes and the approved-tag CI guard, and no longer tells the human to set `completed` after merging.
- [ ] `explainer/index.html` contains no stale Ubuntu `24.04` or `0.1.x` references and reflects the current version and workflow.
- [ ] `just check-template` fails if `explainer/index.html` drifts from `base-image/VERSION` or the Ubuntu release in `base-image/Dockerfile`.

## Verification

```bash
just check-template
```
