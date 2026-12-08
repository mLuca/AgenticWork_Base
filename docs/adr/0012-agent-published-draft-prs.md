# ADR-0012: Agents Publish Draft PRs and Clean Up After Merge (Tier 2 With Verified Protection)

* **Status:** Proposed
* **Date:** 2026-12-08
* **Related Spec:** `docs/specs/0001-agent-published-prs.md`
* **Amends:** ADR-0005 (Tier 2 conditions and permissions) and ADR-0006 (Worker lifecycle after approval, task pick-up, cleanup)

---

## Context

* ADR-0005 made Tier 0 (no `GH_TOKEN` in the container) the default, because the repository was private on GitHub Free and could not protect `main` server-side. In Tier 0 the human pushes, opens PRs, reads CI, fetches, and cleans up after every task, which defeats the goal of a self-driving Worker/Reviewer pair.
* The repository is now public, and an active ruleset on `main` blocks deletion and force-pushes, requires a PR and two status checks, and has no bypass actors. ADR-0005's Tier 2 precondition is met.
* A fine-grained token acts as the human's account. With 0 required approvals, a token holding `Contents: write` and `Pull requests: write` can merge a PR whose required checks pass, and it can create, move or delete tags unless a ruleset prevents it.
* Running a single Worker in the main checkout switches the branch of the host's bind-mounted working tree.

## Decision

1. **Tier 2 is the operating mode wherever its preconditions hold, and recipes verify them.** Agents push `task/*`, `plan/*` and `fix/*` branches and open **draft** PRs only through `just publish`. Before every push, `just publish` checks via the branch-rules API that `main` has active `pull_request`, `non_fast_forward` and `deletion` rules, and it falls back to printing Tier 0 host commands when the token is missing or the check fails. Projects without server-side protection therefore stay on Tier 0 automatically.
2. **Token permissions:** single-repository fine-grained token with Metadata read, Contents read/write, Pull requests read/write and Actions read. **No Workflows** permission, so branches that change `.github/workflows/` need a human push, because agents must not be able to change the CI that gates them without the human seeing it first. **No Administration** permission, so rulesets and settings stay out of agents' reach. Expiry of 90 days at most. Git uses the token only through the recipes' per-command credential helper, never through a persisted helper config.
3. **Server-side hardening that accompanies Tier 2 (human, once per project):** make `Completed tasks carry the approved tag` a required check, protect `refs/tags/base-image/v*` against update and deletion (template only), and enable automatic deletion of merged head branches.
   * Rulesets and repository settings are not copied to repositories created from the template, so these steps are a host-side command, `just setup-github`.
   * It applies tracked definitions from `.github/rulesets/` with the human's own admin `gh` login. It is idempotent, has a dry-run mode, refuses inside the container, and never handles a token.
   * Creating the fine-grained token stays a manual web-UI step that the command explains.
4. **Worker lifecycle after approval (amends ADR-0006 Decision 4):**
   * Run `just record-verdict <id> complete`, `just publish <id>`, then `just pr-status <id>`.
   * Neither recipe writes task state, so completion stays the branch's final reviewed commit.
   * A red CI run sends the task back through a review round (remove `approved`, `in-progress`) that counts toward the 3-round circuit breaker.
   * On green CI the PR is marked ready for review, which signals the human.
5. **Every Worker works in its own worktree** (`just start-task`), including a single Worker.
6. **Task pick-up (amends ADR-0006 Decision 2):**
   * `just pick` returns the next unblocked task from a freshly synced `main`.
   * It skips `human`-tagged tasks and tasks already in flight (a `task/<id>-*` branch or open PR).
   * The single-Captain rule for parallel pairs is unchanged. A single pair may self-pick.
7. **Post-merge cleanup (amends ADR-0006 Decision 3):**
   * `just sync-main` fast-forwards local `main` from the container, which replaces the host's `git pull --ff-only` whenever the container can fetch.
   * `just cleanup-merged` removes worktrees, local and remote branches, and stale Reviewer-clone refs, only for PRs GitHub reports as merged.
   * Both run inside the container before each pick.
8. **The merge stays human, as a soft boundary for now:**
   * `gh pr merge` stays denied in the agent CLI settings and forbidden by `AGENTS.md`.
   * The residual risk is accepted: a prompt-injected agent could merge a PR whose required checks pass. It could not push to `main`, skip required checks, or rewrite history, and a revert PR undoes the merge.
   * Making the merge a hard gate requires a separate agent identity (a machine user or GitHub App) plus one required approving review. That is the documented upgrade path.

## Alternatives Considered

1. **Stay on Tier 0:** Rejected. Every task costs the human 6–8 manual steps that agents can do safely now that `main` is protected.
2. **Grant the Workflows permission:** Rejected for now. Agents could then change the checks that gate their own PRs, and the only safeguard would be the human noticing it during review. Workflow-touching tasks are rare, so a human push for those is cheap.
3. **Agent identity (machine user or GitHub App) with required approval now:** It would make the merge gate hard, but it needs a second account or an App installation and different token handling. Deferred as the upgrade path in Decision 8.
4. **Persist `gh auth setup-git` as the credential helper:** Rejected. VS Code replaces `~/.gitconfig`, and a persisted helper would also authenticate ad-hoc `git push` commands outside the recipes' preconditions.

## Consequences

* **Positive:**
  * Pairs run from task pick-up to a ready-for-review PR and clean up after merge. The human reviews and merges.
  * Pushes happen only after deterministic precondition checks.
  * Derived projects without protection fail closed to Tier 0.
* **Negative / Tradeoffs:**
  * A long-lived write token sits in every agent pane's environment, and ADR-0008's unrestricted egress means a prompt-injected agent could exfiltrate it. Its blast radius is this repository's non-`main` branches, PRs, and creating new tags. The incident runbook gains "revoke and rotate the token".
  * The merge boundary is soft (Decision 8).
  * Workflow-touching branches still need one human push.
* **Follow-up / Doc Impact:**
  * Add `.github/rulesets/`, `scripts/setup-github.sh` and the `just setup-github` step in task `001`; `just init-project` strips the template-only tag ruleset.
  * Update `AGENTS.md` §3 and §6, the `work-task`, `review-task`, `herdr-orchestrate` and `plan-tasks` skills, `README.md`, `.env.example`, and `tasks/README.md`.
  * On acceptance, add "amended by ADR-0012" status notes to ADR-0005 and ADR-0006.
