---
id: "tpl-023"
title: "Human gate: run just setup-github on the host and create the Tier 2 token"
status: completed
priority: high
dependencies: ["tpl-022"]
touches: []
tags: ["template-maintenance", "agent-prs", "github", "human"]
verify:
  - type: assert
    check: "A second `just setup-github` run creates nothing new; the repository has exactly one ruleset per tracked name, each active with no bypass actors; `Completed tasks carry the approved tag` is a required check on main; delete_branch_on_merge is on; a fine-grained single-repo token with the spec 0001 §4.1 permissions is in the host's .env as GH_TOKEN=, and no agent pane has GH_TOKEN in its environment"
completed_at: 2026-12-26
---

# Human Gate: Run `just setup-github` and Create the Tier 2 Token

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.1, §4.2, §4.9, §8 (live dry run)
* `docs/adr/0012-agent-published-draft-prs.md` Decisions 2 and 3
* `tasks/template-repo-task/tpl-022-just-setup-github-and-rulesets.md`

## Context & Scope

Agents can't change rulesets or create tokens (no Administration permission, and fine-grained tokens are created only in the web UI). These steps are the human's, on the Windows host, from Git Bash (`just` is not installed there).

Steps:
1. `git pull --ff-only` on the host after `tpl-022` merges.
2. `bash scripts/setup-github.sh --dry-run` and read the planned actions. The existing `PRs for main` ruleset should be `applied` (not a second one created).
3. `bash scripts/setup-github.sh`, then run it again and confirm nothing new is created.
4. Create the fine-grained token exactly as the script prints (this repository only; Metadata read, Contents read/write, Pull requests read/write, Actions read; no Workflows, no Administration; expiry at most 90 days).
5. Put it in `.env` at the repository root as `GH_TOKEN=...`. Do **not** uncomment `runArgs` in `.devcontainer/devcontainer.json`.
6. In the container, confirm `env | grep GH_TOKEN` is empty in the Worker and Reviewer panes.

Out of scope:
* The end-to-end pair run: `tpl-025`.

## Acceptance Criteria

* [ ] Rulesets applied and verified as in the `verify` assertion.
* [ ] The token exists with the listed permissions and expiry, and is only in `.env`.
* [ ] No secret was committed (`git status` shows `.env` ignored).

## Verification

* Second `setup-github` run output, the repository's Rules page, and `env | grep GH_TOKEN` in both panes.
