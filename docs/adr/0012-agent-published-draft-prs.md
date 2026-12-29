# ADR-0012: Agents Publish Draft PRs and Clean Up After Merge (Tier 2 With Verified Protection)

* **Status:** Accepted (2026-12-08; Decision 8 amended by ADR-0013, ADR-0014 and ADR-0015)
* **Date:** 2026-12-08
* **Related Spec:** `docs/specs/0001-agent-published-prs.md` (exists only in the template repository; `just init-project` removes it in derived projects)
* **Amends:** ADR-0005 (Tier 2 conditions, permissions and token delivery) and ADR-0006 (Worker lifecycle after approval, task pick-up, cleanup)

---

## Context

* ADR-0005 made Tier 0 (no `GH_TOKEN` in the container) the default, because the repository was private on GitHub Free and could not protect `main` server-side. In Tier 0 the human pushes, opens PRs, reads CI, fetches, and cleans up after every task, which defeats the goal of a self-driving Worker/Reviewer pair.
* The repository is now public, and an active ruleset on `main` blocks deletion and force-pushes, requires a PR and two status checks, and has no bypass actors. ADR-0005's Tier 2 precondition is met.
* A fine-grained token acts as the human's account. With 0 required approvals, a token holding `Contents: write` and `Pull requests: write` can merge a PR whose required checks pass, and it can create, move or delete tags unless a ruleset prevents it.
* Every required check runs scripts from the PR's own checkout, so a PR can weaken the checks that gate it without touching `.github/workflows/`.
* The branch-rules API that a Metadata-read token can call reports rules but not bypass actors.
* Docker refuses to start when an `--env-file` path is missing, so the tracked `devcontainer.json` can't enable `.env` for every clone (ADR-0011).
* Running a single Worker in the main checkout switches the branch of the host's bind-mounted working tree.

## Decision

1. **Tier 2 is the operating mode wherever its preconditions hold, and recipes verify them.**
   * Agents push `task/*`, `plan/*` and `fix/*` branches and open **draft** PRs only through `just publish`.
   * Before every push, `just publish` checks via the branch-rules API that `main` has active `pull_request`, `non_fast_forward` and `deletion` rules and requires the task-approval check. It falls back to printing Tier 0 host commands when the token is missing or the check fails, so projects without server-side protection stay on Tier 0 automatically.
   * That API can't show bypass actors, so empty bypass lists are guaranteed by `just setup-github` (Decision 3), not by `publish`.
2. **Token permissions and delivery:**
   * Single-repository fine-grained token with Metadata read, Contents read/write, Pull requests read/write and Actions read, expiring within 90 days.
   * **No Workflows** permission, so workflow definitions (triggers, `permissions:`, secrets access, pinned actions) can't change without a human push. This doesn't stop a PR from weakening the scripts the checks run (Decision 8).
   * **No Administration** permission, so rulesets and settings stay out of agents' reach.
   * The token lives in the gitignored `.env` and **only the recipes read it**, without sourcing the file, passing it to the `gh` and `git` processes they start. No agent pane has it in its environment, the `runArgs --env-file` line stays commented out, and Git uses the token only through a per-command credential helper. Denying `.env` reads in the agent CLI settings is a soft guard on top. For `agy` that deny list is baked into the base image, so its rule ships with the next image bump.
3. **Server-side hardening that accompanies Tier 2 (human, once per project):** make `Completed tasks carry the approved tag` a required check, protect `refs/tags/base-image/v*` against update and deletion (template only), and enable automatic deletion of merged head branches.
   * Rulesets and repository settings are not copied to repositories created from the template, so these steps are a host-side command, `just setup-github`.
   * It applies tracked definitions from `.github/rulesets/` with the human's own admin `gh` login, finding rulesets by name and replacing them by id, and reads each one back to confirm it is active with no bypass actors. It has a dry-run mode, refuses inside the container, and never handles a token.
   * Template-only rules live in separate `template-*.json` rulesets, so `just init-project` stays delete-only (ADR-0007).
   * Creating the fine-grained token stays a manual web-UI step that the command explains.
4. **Worker lifecycle after approval (amends ADR-0006 Decision 4):**
   * Run `just record-verdict <id> complete`, `just publish <id>`, then `just pr-status <id>`.
   * Neither recipe writes task state, so completion stays the branch's final reviewed commit.
   * Red CI, a merge conflict, or a human change request goes through `just reopen`, which starts the next review round toward the 3-round circuit breaker and turns the PR back into a draft. After round 3 it sets `blocked`, pushes that commit, and escalates.
   * On green CI the PR is marked ready for review, which signals the human.
5. **Every Worker works in its own worktree** (`just start-task`), including a single Worker.
6. **Task pick-up (amends ADR-0006 Decision 2):**
   * `just pick` returns the next unblocked task from a freshly synced `main`, considering every unblocked task in priority order.
   * It skips `human`-tagged tasks, tasks already in flight (a `task/<id>-*` branch or open PR), and tasks whose `touches:` overlap an in-flight task. It stops while 2 agent PRs (`task/*` heads) are open.
   * The single-Captain rule for parallel pairs is unchanged. A single pair may self-pick.
7. **Post-merge cleanup (amends ADR-0006 Decision 3):**
   * `just sync-main` fast-forwards local `main` from the container, which replaces the host's `git pull --ff-only` whenever the container can fetch.
   * `just cleanup-merged` removes worktrees, local and remote branches, and stale Reviewer-clone refs, only for PRs GitHub reports as merged **at the branch's current tip**, so a reused branch name never loses commits.
   * Both run inside the container before each pick.
8. **The merge stays human, as a soft boundary for now:**
   * `gh pr merge` stays denied in the agent CLI settings and forbidden by `AGENTS.md`.
   * The residual risk is accepted: an agent that reads the token, or anyone holding a leaked one, can merge a PR whose required checks pass, and those checks can be weakened inside the PR itself. `just publish` lists changes to gate files in the PR body so the human sees them. The token can't push to `main`, rewrite history, or change rulesets or workflow definitions, and a revert PR undoes a merge.
   * Making the merge a hard gate requires a separate agent identity (a machine user or GitHub App) plus one required approving review. That is the documented upgrade path.
9. **No untrusted external input:** agents act only on task files from `main` and their own branches. The recipes don't show them issues, PRs or comments by other accounts. Processing such input would trigger ADR-0008's egress-filtering requirement and needs its own ADR.

## Alternatives Considered

1. **Stay on Tier 0:** Rejected. Every task costs the human 6–8 manual steps that agents can do safely now that `main` is protected.
2. **Grant the Workflows permission:** Rejected for now. Agents could then change workflow triggers, permissions and secrets access, and the only safeguard would be the human noticing it during review. Workflow-touching tasks are rare, so a human push for those is cheap.
3. **Agent identity (machine user or GitHub App) with required approval now:** It would make the merge gate hard, but it needs a second account or an App installation and different token handling. Deferred as the upgrade path in Decision 8.
4. **Persist `gh auth setup-git` as the credential helper:** Rejected. VS Code replaces `~/.gitconfig`, and a persisted helper would also authenticate ad-hoc `git push` commands outside the recipes' preconditions.
5. **Deliver the token through `runArgs --env-file`:** Rejected. Every pane, including the Reviewer's, would hold the token in its environment, and the tracked line would have to be uncommented locally because fresh clones have no `.env`.

## Consequences

* **Positive:**
  * Pairs run from task pick-up to a ready-for-review PR and clean up after merge. The human reviews and merges.
  * Pushes happen only after deterministic precondition checks.
  * Derived projects without protection fail closed to Tier 0.
  * Ad-hoc `gh` and `git push` commands in agent panes have no credential.
* **Negative / Tradeoffs:**
  * A long-lived write token sits in `.env`, which an agent can still read, and ADR-0008's unrestricted egress means a prompt-injected agent could exfiltrate it. Its blast radius is this repository's non-`main` branches and PRs, creating new tags, and merging PRs whose required checks pass. The incident runbook gains "revoke the token, check recent merges, revert, and rotate".
  * The merge boundary is soft, and required checks prove consistency, not review (Decision 8).
  * The token can create new `base-image/v*` tags. Removing a bogus one means relaxing the tag ruleset briefly.
  * Bypass actors are checked only when `just setup-github` runs.
  * Workflow-touching branches still need one human push.
* **Follow-up / Doc Impact:**
  * Add `.github/rulesets/` (`main.json` plus the template-only `template-*.json`), `scripts/setup-github.sh` and the `just setup-github` step in task `001`; `just init-project` deletes the template-only rulesets.
  * Update `AGENTS.md` §3 and §6, the `work-task`, `review-task`, `herdr-orchestrate` and `plan-tasks` skills, `README.md`, `explainer/index.html`, `.env.example`, `.claude/settings.json`, and `tasks/README.md`.
  * Add the `agy` `.env` deny rules to `base-image/agent-container-init.sh` in a separate task bundled with the next image version bump.
  * On acceptance, add "amended by ADR-0012" status notes to ADR-0005 and ADR-0006.
