# Spec 0001: Agent-Driven Task Pick-Up, Draft PRs, and Post-Merge Cleanup

* **Status:** Draft
* **Date:** 2026-12-08
* **Related ADRs:** `docs/adr/0012-agent-published-draft-prs.md` (Proposed; amends ADR-0005 and ADR-0006), ADR-0002, ADR-0008, ADR-0010

---

## 1. Problem Statement

A Worker/Reviewer pair can take a task from claim to `[REVIEW:APPROVED]` on its own, but everything around that loop is manual. Running `tpl-013` took these human steps:

* fetching and fast-forwarding `main` on the host;
* creating the worktree and its `.claude/skills` link;
* telling the Worker which task to take;
* pushing the branch, opening the PR, and reading CI;
* closing a superseded PR;
* deleting merged branches and removing worktrees afterwards.

The human wants the pair to do all of that. The human keeps the merge.

The manual steps come from one default. ADR-0005 makes **Tier 0** (no `GH_TOKEN` in the container) the default because, when it was written, the repository was private on GitHub Free and could not protect `main` server-side. That has changed. The repository is now **public**, and an active ruleset ("PRs for main") on `refs/heads/main` blocks deletion and force-pushes, requires a pull request, requires the `Workflow & Tooling Checks` and `Base Image Pin & Version Checks` checks, and has no bypass actors. ADR-0005's precondition for **Tier 2** (agents push branches and open draft PRs) is met.

## 2. Goals

* A pair picks the next eligible task, works in its own worktree, and after approval pushes the branch and opens a **draft PR** without human steps.
* The Worker watches CI on its PR and fixes failures through the normal review loop.
* After the human merges, the pair cleans up everything it created for the task: the worktree, local branches, the remote branch, and stale Reviewer-clone refs.
* Every step that touches GitHub is a deterministic `just` recipe with preconditions, in the style of `just handoff`, so agents don't improvise `git push` or `gh` commands.
* Pushing fails closed. A recipe pushes only when `main` is verifiably protected server-side, so a derived project without protection stays on Tier 0 automatically.
* Tier 0 keeps working unchanged. Without `GH_TOKEN` the recipes print the host commands instead of failing obscurely.

## 3. Non-Goals

* **Merging.** The human merges every PR. Section 4.7 covers how hard that boundary is.
* **Building or tagging base images and rebuilding the devcontainer.** Agents have no Docker access, and giving them Docker would break the sandbox (ADR-0003). `human`-tagged tasks stay with the human.
* **Approving specs and task plans.** The human gates in `AGENTS.md` §3 stay. The Captain may *publish* `plan/*` branches as draft PRs, but the human approves and merges them.
* **Pushing to or rewriting `main`, force-pushing any branch, or deleting tags.**
* **Changing GitHub settings from the container.** Rulesets and repository settings are configured by the human. The token gets no `Administration` permission.
* **A GitHub App or bot account.** It is listed as an upgrade path in Section 4.7, not built here.

## 4. Proposed Design

### 4.1 Credential (human, one-time per project)

A **fine-grained personal access token** scoped to this single repository, passed through the gitignored `.env` (`.env.example` Tier 2, with the `runArgs` line enabled), with an expiry of 90 days at most:

| Permission | Level | Needed for |
| :--- | :--- | :--- |
| Metadata | Read | Mandatory; reading branch rules |
| Contents | Read and write | Pushing `task/*`, `plan/*`, `fix/*` branches; deleting them after merge |
| Pull requests | Read and write | Creating draft PRs, marking them ready, commenting, closing superseded PRs |
| Actions | Read | `gh pr checks`, `gh run view --log-failed` |
| Workflows | **None** (see Decision D2) | Pushing commits that change `.github/workflows/` |
| Administration | **None** | Never: rulesets stay out of agents' reach |

Git authenticates with the token only through the recipes, using `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push ...`. Nothing is written to `~/.gitconfig`, which VS Code replaces anyway (see `tpl-015`), or to `/etc/gitconfig`. The `herdr-start` self-test (ADR-0010) keeps passing because it removes `GH_TOKEN` before checking for forwarded credentials. The ADR-0010 host settings remain required, so agents only ever hold this narrow token and never the human's account-wide sign-in.

### 4.2 Server-side preconditions (human, once per project via `just setup-github`, 4.9; verified by the recipes)

* Ruleset on `main`, already in place: pull request required, `non_fast_forward`, `deletion`, required checks, no bypass actors.
* **Add** `Completed tasks carry the approved tag` to the required status checks, so the ADR-0006 guard is enforced and not just reported.
* **Add** a tag ruleset for `refs/tags/base-image/v*` that blocks updates and deletion. Contents-write could otherwise move or delete version tags (ADR-0007). Creation stays allowed, because the human creates tags with the same account identity.
* **Enable** "Automatically delete head branches" in the repository settings, so merged branches disappear from GitHub without agents deleting remote branches.

`just publish` checks the first item before every push: `gh api repos/{owner}/{repo}/rules/branches/main` must report active `pull_request`, `non_fast_forward` and `deletion` rules. If the check fails, or if the API is unreachable, the recipe refuses to push and prints the Tier 0 host commands.

### 4.3 New and changed recipes (`justfile` / `scripts/task-workflow.sh`)

All recipes are idempotent, refuse on `main`/`master`, never force-push, and never write task state after the completion commit, so completion stays the branch's final commit under ADR-0006 Decision 4.

* **`just sync-main`**: `git fetch --prune origin`, then fast-forwards local `main` to `origin/main`. If `main` is checked out in the main checkout, it runs `git merge --ff-only` there. Otherwise it updates the ref with `git fetch origin main:main`. It refuses on divergence and never creates a commit on `main`. Fetching needs no token on a public repository; on a private one it uses the token helper as in 4.1.
* **`just start-task <id>`**: precondition is a fresh `main` (it runs `sync-main`). It creates the worktree `.worktrees/task-<id>` on `task/<id>-<slug>` from `main`, or from a base the task file names explicitly, for example `tpl-013`'s Dependabot branch. It links `.claude/skills` and prints the worktree path. Claiming stays in `work-task`.
* **`just pick`**: replaces ad-hoc `taskmd next` for agents. It runs `sync-main`, then returns the highest-priority unblocked `pending` task, skipping:
  * tasks tagged `human`;
  * tasks with a local or remote `task/<id>-*` branch, or an open PR from one, meaning they are already in flight;
  * in `AgenticWork_Base`, tasks without the `template-maintenance` tag, replacing `just next-template`.

  It exits non-zero with a clear reason when nothing is eligible, or when only `human` tasks remain ("next step needs the human: tpl-014").
* **`just publish [<id>]`**: Worker, after `just record-verdict <id> complete`; or Captain, for a `plan/*` or `fix/*` branch without an id. It checks:
  * the branch is `task/*`, `plan/*` or `fix/*`;
  * for task branches, the task is `completed` with `approved`;
  * the tree is clean and `GH_TOKEN` is present;
  * the 4.2 rules are verified.

  Then it pushes with `git push -u origin <branch>` (no `--force`) and opens a draft PR. The PR is titled from the task title, its body links the task file and spec and summarizes the worklog's review rounds, and it ends with the template's attribution. If a PR for the branch already exists, the recipe reuses it. It prints one envelope line: `[PR:OPENED] task=<id> branch=<b> pr=<url>`.
* **`just pr-status [<id>]`**: wraps `gh pr checks --watch` with a timeout (default 30 min) and prints `[CI:GREEN]`, `[CI:RED] failed=<names>` or `[CI:TIMEOUT]`. On green it marks the PR ready for review (`gh pr ready`, Decision D3).
* **`just cleanup-merged`**: for every local `task/*`, `plan/*` or `fix/*` branch whose PR is **merged**, it:
  * removes its worktree (`git worktree remove`, never `--force`; a dirty worktree is reported and kept);
  * deletes the local branch, including squash-merged ones that `git branch -d` can't see as merged, so it uses `git branch -D` only after GitHub confirms the merge;
  * deletes the remote branch if it still exists;
  * runs `git fetch --prune` in the Reviewer clone and deletes its stale local branches;
  * runs `git worktree prune`.

  Branches whose PR is open, closed-unmerged, or missing are listed and left alone. It always runs **inside the container**, because worktrees record container paths (`herdr-orchestrate`).

### 4.4 Worker lifecycle (skills: `work-task`, `herdr-orchestrate`, `review-task`)

1. `just cleanup-merged`, then `just pick`, unless the Captain assigned an id.
2. `just start-task <id>`, then claim in the worktree (unchanged). A Worker **always** works in its own worktree, even when it runs alone, because the main checkout is the host's bind-mounted working tree, and switching branches there switches the host's checkout too.
3. TDD, `just handoff`, review rounds, `just record-verdict` (unchanged).
4. On `[REVIEW:APPROVED]`: `just record-verdict <id> complete`, `just publish <id>`, then `just pr-status <id>`.
5. On `[CI:RED]`: run `taskmd set <id> --status in-progress --remove-tag approved`, commit, read `gh run view --log-failed`, fix test-first, hand off the next round, push, and watch again. That round counts toward the 3-round circuit breaker.
6. On `[CI:GREEN]`, the PR is marked ready and the Worker reports the PR URL to the Captain or human. It may continue with step 1 for the next task (Decision D4). `pick` then also refuses while 2 agent PRs are already open.
7. If the human requests changes on the PR, the Worker returns to that task's worktree, sets `in-progress`, removes `approved`, and runs the next review round (as today).

The Reviewer is unchanged, apart from `just cleanup-merged` pruning its clone. It never pushes.

### 4.5 Captain (single dispatcher, ADR-0006 Decision 2)

* **With parallel pairs:** the Captain pane runs `just cleanup-merged` and `just pick` repeatedly, using `taskmd tracks` for conflict-free tracks, and assigns explicit ids. Workers don't self-pick.
* **With a single pair:** the Worker may self-pick with `just pick`. That is allowed today for a standalone Worker, and `pick`'s in-flight filter makes it safe across sessions.
* **Plan branches:** the Captain publishes `plan/*` branches with `just publish` (draft PR). The human approves and merges them as today.
* **Superseded PRs:** closing a superseded PR, for example a Dependabot PR replaced by a task PR, is done by the Worker in its task with `gh pr close <n> --comment ...`, when the task file says so.

### 4.6 Fallback in Tier 0

Without `GH_TOKEN`, or when the 4.2 check fails, `publish`, `pr-status` and the remote parts of `cleanup-merged` print the exact host commands and exit with a distinct code (for example 3, "needs host"). `sync-main`, `start-task`, `pick` and the local part of `cleanup-merged` still work, read-only against a public remote.

### 4.7 The merge boundary (Decision D1)

A token with `Contents: write` and `Pull requests: write` **can** merge a PR whose required checks pass, because the ruleset requires 0 approvals. You can't approve your own PR, and the token acts as the human's account. Two options:

* **A, recommended now.** A soft boundary: `gh pr merge` stays denied in `.claude/settings.json` and the `agy` deny list, and skills and `AGENTS.md` forbid merging. ADR-0012 records the residual risk. A prompt-injected agent could merge a PR whose required checks pass, which could include the task-approval guard, but couldn't bypass the checks, push to `main`, or rewrite history. The merge is recoverable with a revert PR.
* **B, upgrade path.** Agents use their own GitHub identity: a machine user or a GitHub App installation token. The ruleset then requires 1 approving review, and the human's approval is the hard merge gate. This needs a second account or an App and changes the token setup, so it stays out of scope.

### 4.8 Decisions for the Human Gate

| Id | Decision | Recommendation | Alternative |
| :--- | :--- | :--- | :--- |
| D1 | How hard the merge boundary is (4.7) | A: soft boundary, residual risk recorded in ADR-0012 | B: agent identity plus 1 required approval (later upgrade) |
| D2 | Workflows permission on the token | None: workflow-touching branches need one human push | Grant it, so agents can push CI changes, reviewed only by the human at merge |
| D3 | PR state after green CI | Mark ready for review (`gh pr ready`), so "draft" means the agent is still working | Leave it as a draft; the human marks it ready |
| D4 | Continue before merge | Yes: the Worker picks the next eligible task once its PR is ready, with at most 2 open agent PRs at a time | Stop after each PR until the human merges |

### 4.9 `just setup-github`: one command for the per-project GitHub setup (human, on the host)

GitHub doesn't copy rulesets or repository settings to repositories created from a template, so every project needs the 4.2 setup. The VS Code settings are per host, not per project. Everything except the token can be done through the API, so one host-side command replaces the manual clicks.

* **Entry points:** `scripts/setup-github.sh`, wrapped by `just setup-github [--dry-run]`. The script needs only `bash`, `git` and `gh`, using `gh`'s built-in `--jq` and no separate `jq`, so it also runs from Git Bash on a Windows host without `just`. There is no PowerShell twin, so there is nothing to drift.
* **Where it runs:** on the host, with the human's own `gh` login, which must have admin rights on the repository. It refuses inside the container (`AGENTIC_WORK_CONTAINER=1`): the agents' token deliberately has no Administration permission, and the human's admin login never enters the container.
* **Source of truth:** ruleset definitions are tracked files, so changes to them go through PRs like any other change.
  * `.github/rulesets/main.json`: the `main` ruleset of 4.2, with the required checks `Workflow & Tooling Checks` and `Completed tasks carry the approved tag`. Derived projects adjust the check names when their CI changes.
  * `.github/rulesets/base-image-tags.json`, **template only**: blocks updates and deletion of `refs/tags/base-image/v*`. The script applies it only when `.agentic-template` exists, and `just init-project` deletes the file.
  * In `AgenticWork_Base`, `main.json` also lists `Base Image Pin & Version Checks`. That check name comes from `template-ci.yml`, so `just init-project` removes it from derived projects' `main.json`.
* **Behaviour:**
  1. It resolves `owner/repo` from `gh repo view` and confirms the login has admin rights. If not, it stops before changing anything.
  2. It looks each ruleset up by `name`. If the ruleset is missing, it creates it (POST). If it differs from the tracked file, it updates it (PUT). If it matches, it does nothing. It prints `created`, `updated` or `unchanged` per ruleset. Rulesets with other names are never modified or deleted.
  3. It enables `delete_branch_on_merge` on the repository (PATCH), unless that is already set.
  4. It warns about any required check name that has never reported a result on `main`'s latest commit, because a typo there would block every PR.
  5. Finally, it prints the token instructions: the permission table from 4.1, the restriction to this single repository, the 90-day expiry, the `.env` and `runArgs` steps, and the link to GitHub's fine-grained token page. Fine-grained tokens can only be created in the web UI, so this one step stays manual. The script never reads, asks for, or stores a token.
  6. With `--dry-run`, it prints what it would create, update or change, and makes no write calls.
* **Plans without rulesets:** on a private repository on GitHub Free, the rulesets API returns 403. The script still applies the repository setting, then explains that the project stays on Tier 0 and exits with code 3. `just publish` reaches the same conclusion by itself (4.2).
* **Onboarding:** `tasks/001-configure-project-toolchain.md` gains a step after `just init-project`: run `just setup-github` on the host, create the token as printed, and enable `.env`. The step is marked as a human action.

## 5. Edge Cases & Failure Modes

| Scenario | Expected Behavior |
| :--- | :--- |
| No `GH_TOKEN` (Tier 0) | `publish` and `pr-status` print the host commands and exit 3. Local recipes work. |
| `main` not protected, rules API unreachable, or the token lacks Metadata read | `publish` refuses to push (fail closed) and prints why and the Tier 0 commands. |
| Branch changes `.github/workflows/` and the token has no Workflows permission | GitHub rejects the push. `publish` detects that error, prints "needs host push (workflow files changed)", and exits 3. The human pushes once and the Worker continues from `pr-status`. |
| `main` moved after the branch was cut | No action needed (strict status checks are off). If GitHub reports conflicts (`mergeable: CONFLICTING`), the Worker sets `in-progress`, merges `origin/main` into the branch, and runs a review round. |
| CI red after publish | A review round as in 4.4 step 5. After round 3, escalate with `[ESCALATE:BLOCKED]`. |
| `pr-status` times out | Prints `[CI:TIMEOUT]`, leaves the PR as a draft, and the Worker reports to the human. |
| PR already exists for the branch | `publish` reuses it, pushes new commits (fast-forward only), and prints the same envelope. |
| Two Workers pick the same task | `pick` skips tasks with a `task/<id>-*` branch or an open PR. A residual race between two `pick` calls before either pushes is avoided by having a single Captain with parallel pairs. |
| Only `human` tasks remain eligible | `pick` exits non-zero with "next step needs the human: <id>". The pair stops. |
| Worktree dirty during cleanup | Left in place and reported. Never `--force`. |
| PR closed without merge | `cleanup-merged` leaves the branch and worktree and lists them for the human. |
| Token expired or revoked | `gh` fails with 401. Recipes report "token invalid or expired, see `.env.example`" and fall back to Tier 0 output. |
| Token leaks (ADR-0008 egress) | Blast radius: this repository's non-`main` branches, PRs, and creating new tags. Runbook: revoke the token, check the repository's branches, PRs and tags, and rotate it. |
| Derived project from the template | Starts on Tier 0. It gets Tier 2 only after the human runs `just setup-github` and adds a token, which `publish` verifies. |
| `setup-github` run inside the container | Refuses with "run on the host with your own `gh` login (needs admin)". |
| `setup-github` without admin rights, or `gh` not logged in | Stops before any write and says which login it found. |
| `setup-github` on a private GitHub Free repo | Applies `delete_branch_on_merge`, explains that rulesets need a public repo or a paid plan (Tier 0 stays), and exits 3. |
| A required check name in `main.json` has never run | Ruleset is still applied, with a loud warning naming the check, because a typo there blocks every PR. |
| Ruleset edited by hand in the GitHub UI | The next `setup-github` reports `updated` and restores the tracked definition. `--dry-run` shows the difference first. |

## 6. Architecture & ADR Impact

* **New ADR:** `docs/adr/0012-agent-published-draft-prs.md` (Proposed). It amends ADR-0005 (Tier 2 becomes the mode when preconditions are verified mechanically, and the Workflows and Administration permissions are excluded) and ADR-0006 (Workers publish after completion, mandatory worktrees, `pick`, post-merge cleanup, and the CI-red loop). On acceptance, ADR-0005 and ADR-0006 get "amended by ADR-0012" status notes.
* `AGENTS.md` §3 (Execute and Merge stages), the four workflow skills, `README.md` (Quick Start and Workflow), `.env.example` (Tier 2 permission table) and `tasks/README.md` are updated to match.
* `docs/architecture.md` is still the template placeholder in this repository, so there is no change there.
* `just init-project` keeps ADR-0012 (it describes machinery derived projects use) and deletes this spec as template history. It also deletes `.github/rulesets/base-image-tags.json` and removes the template-only `Base Image Pin & Version Checks` entry from `.github/rulesets/main.json`.
* `tasks/001-configure-project-toolchain.md` gains the `just setup-github` onboarding step (4.9).

## 7. Acceptance Criteria

* [ ] With a valid Tier 2 token and the 4.2 rules in place, a single pair completes a template task end to end with no human step before the merge: `pick`, `start-task`, claim, review, `complete`, `publish` (draft PR), and `pr-status` marking it ready on green CI.
* [ ] After the human merges, `just cleanup-merged` removes the task's worktree, local branch, remote branch (if still present) and stale Reviewer-clone branch, and leaves unmerged work untouched.
* [ ] `just publish` refuses to push when `GH_TOKEN` is missing or `main` lacks the required rules (tested with a stubbed `gh`), and never pushes `main`, never force-pushes, and never commits task state.
* [ ] `just pick` never returns a `human` task, an in-flight task, or (in `AgenticWork_Base`) derived-project task `001`.
* [ ] A red CI run takes the task back through a review round that counts toward the circuit breaker.
* [ ] Tier 0 behaviour is unchanged: without a token, every recipe that needs GitHub prints host commands and exits 3.
* [ ] `just setup-github` on the host creates or updates the tracked rulesets and enables `delete_branch_on_merge`. A second run reports everything `unchanged`, `--dry-run` makes no write calls, and the script refuses inside the container. It applies the tag ruleset only in `AgenticWork_Base`, and never touches rulesets with other names or handles a token.
* [ ] In a fresh derived project, `just init-project` followed by `just setup-github` and the printed token steps is the whole per-project GitHub setup, and task `001` describes it.
* [ ] ADR-0012 is accepted, and `AGENTS.md`, the skills, `README.md` and `.env.example` describe the same lifecycle.
* [ ] `just check-template` passes.

## 8. Verification Plan

* **`bats`** (temp repos, with a stub `gh` on `PATH` that records calls and returns canned JSON; real `git` and `taskmd`):
  * `sync-main` (fast-forward, divergence refusal, non-checked-out `main`);
  * `start-task` (worktree path, skills link, explicit base);
  * `pick` (human, in-flight and `001` filters; the exit message);
  * `publish` (all refusals, the push target and the absence of `--force`, PR reuse, the envelope, no commit after completion, the workflow-file push rejection);
  * `pr-status` (green, red and timeout outputs; `gh pr ready` only on green);
  * `cleanup-merged` (squash-merged branch removed, dirty worktree kept, open/closed PR branches untouched);
  * `setup-github`: refusal in the container and without admin; create, update and unchanged paths; `--dry-run` with no write calls; the 403 private-repo path with exit 3; the tag ruleset only with `.agentic-template`; other rulesets untouched; no token in its output or calls. The tests also check that `main.json` and `base-image-tags.json` are valid JSON, and that every required check name in `main.json` matches a job `name:` in `.github/workflows/`.
* **`init-project` bats:** extend the existing tests to check that the tag ruleset file is deleted and that the template-only check name is removed from `main.json`.
* **Live dry run (human):**
  * Run `just setup-github --dry-run`, then `just setup-github` on the host, and confirm that a second run reports everything `unchanged`. Create the token as printed, start a pair, let it run one small template task to a ready PR, merge, and confirm `cleanup-merged` leaves only `main`.
  * Confirm the tag ruleset by attempting `git push origin :refs/tags/base-image/v0.2.2` from the container with the token. It must be rejected.
  * Confirm `gh pr merge` is denied by the agent CLI settings.
