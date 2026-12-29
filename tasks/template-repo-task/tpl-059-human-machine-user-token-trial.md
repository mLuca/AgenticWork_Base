---
id: "tpl-059"
title: "Human gate: give the agents their own GitHub account and try its token with the recipes"
status: completed
priority: high
dependencies: []
touches: []
tags: ["template-maintenance", "approval-gate", "human"]
verify:
  - type: assert
    check: "mLuca-Agents is a collaborator with write access; the main checkout's .env holds its classic token (public_repo only, at most 90 days); a PR that an agent published with just publish and watched with just pr-status shows mLuca-Agents as its author; the old fine-grained token is revoked"
completed_at: 2026-12-29
---

# Human Gate: The Agents' Own Account

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.4 (identity, token, "To confirm"), §5
* `docs/adr/0013-agent-agnostic-guards.md` Decision 2

## Context & Scope

The approval gate only works if the agents aren't you: GitHub refuses an author's approval of their own PR, and your account is an admin. The account `mLuca-Agents` exists already. This task needs no code change and can run next to `tpl-060` and `tpl-061`. Until `tpl-065` the project keeps the `human` gate, so the new token can still merge a green PR, like today's.

Steps, on the host and in the browser:
1. Turn on two-factor authentication for `mLuca-Agents`.
2. As `mLuca`, invite `mLuca-Agents` to this repository. A collaborator on a personal repository always gets write access without admin rights; in an organization, choose **Write**, not Maintain or Admin. Accept the invitation as `mLuca-Agents`.
3. As `mLuca-Agents`, create a **classic** token: scope `public_repo` only, expiry at most 90 days. No `workflow`, `admin:*` or `delete_repo`. Fine-grained tokens don't work for a collaborator on a personal repository.
4. Replace the value of `GH_TOKEN` in the main checkout's `.env`. No rebuild is needed.
5. Let the agents publish their next PR as usual (`tpl-060`, `tpl-061` or a `fix/*` PR) and note in the worklog which of these worked with the new token:
   * `just publish`: branch rules read, push, draft PR created;
   * `just pr-status`: checks read, PR marked ready, your comments shown;
   * `just pick` and `just cleanup-merged`: PRs counted and judged;
   * if they come up: the log of a failed run, `just reopen` (back to draft, comment), deleting a remote branch.
6. Revoke the old fine-grained token of `mLuca` once steps 1 to 5 work.

If an operation fails, put the old token back and log a `FOLLOW-UP:` with the message. Complete this task afterwards on a `plan/*` branch: `just publish` refuses a `task/*` branch without the `approved` tag, which a `human` task doesn't have. Never paste a token into a task, a worklog, a PR or an agent's pane.

Out of scope:
* The approval ruleset and the switch to `merge_gate: "approval"`: `tpl-065`.

## Acceptance Criteria

* [ ] The `verify` assertion holds.
* [ ] The worklog lists each operation of step 5 as worked, failed or not exercised. `tpl-065` covers the last group.

## Verification

* The author of the published PR, the repository's collaborator list, and the token's page in the settings of `mLuca-Agents`.
