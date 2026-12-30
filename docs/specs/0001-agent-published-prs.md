# Spec 0001: Agent-Driven Task Pick-Up, Draft PRs, and Post-Merge Cleanup

* **Status:** Implemented (2026-12-27, live run `tpl-025`); approved 2026-12-08; amended 2026-12-24 (follow-ups from `tpl-017`: local `main` ref update, offline option for a private remote without a token, credential helper cleared on tokenless fetches) and 2026-12-30 (`tpl-076`: `publish` relies on the gate run of `just handoff`, §4.3)
* **Date:** 2026-12-08
* **Related ADRs:** `docs/adr/0012-agent-published-draft-prs.md` (Accepted; amends ADR-0005 and ADR-0006), ADR-0002, ADR-0007, ADR-0008, ADR-0010, ADR-0011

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
* Every step that touches GitHub is a deterministic `just` recipe with preconditions, in the style of `just handoff`, so agents don't improvise `git push` or `gh` commands. Only the recipes hold the token (4.1).
* Pushing fails closed. A recipe pushes only when `main` is verifiably protected server-side, so a derived project without protection stays on Tier 0 automatically.
* Tier 0 keeps working unchanged. Without a token the recipes print the host commands instead of failing obscurely.

## 3. Non-Goals

* **Merging.** The human merges every PR. Section 4.7 covers how hard that boundary is.
* **Building or tagging base images and rebuilding the devcontainer.** Agents have no Docker access, and giving them Docker would break the sandbox (ADR-0003). `human`-tagged tasks stay with the human.
* **Approving specs and task plans.** The human gates in `AGENTS.md` §3 stay. The Captain may *publish* `plan/*` branches as draft PRs, but the human approves and merges them.
* **Pushing to or rewriting `main`, force-pushing any branch, or deleting tags.**
* **Changing GitHub settings from the container.** Rulesets and repository settings are configured by the human (4.9). The token gets no `Administration` permission.
* **Acting on untrusted external input.** Agents don't read issues, PRs or comments written by other accounts (see 4.10). Network egress filtering (ADR-0008 Decision 5) stays out of scope as long as that holds.
* **A GitHub App or bot account.** It is listed as an upgrade path in Section 4.7, not built here.

## 4. Proposed Design

### 4.1 Credential (human, one-time per project)

A **fine-grained personal access token** scoped to this single repository, with an expiry of 90 days at most:

| Permission | Level | Needed for |
| :--- | :--- | :--- |
| Metadata | Read | Mandatory; reading branch rules |
| Contents | Read and write | Pushing `task/*`, `plan/*`, `fix/*` branches; deleting them after merge |
| Pull requests | Read and write | Creating draft PRs, marking them ready or draft, commenting, closing superseded PRs |
| Actions | Read | Reading check results and failed-job logs |
| Workflows | **None** (see Decision D2) | Pushing commits that change `.github/workflows/` |
| Administration | **None** | Never: rulesets stay out of agents' reach |

**Delivery (Decision D5):** the token goes into the gitignored `.env` in the main checkout as a `GH_TOKEN=...` line, and **only the recipes read it**. `.devcontainer/devcontainer.json` keeps its `runArgs --env-file` line commented out, so:

* fresh clones still start (Docker refuses a missing `--env-file`, ADR-0011);
* no agent pane, including the Reviewer's, has `GH_TOKEN` in its environment, so an ad-hoc `gh` or `git push` has no credential;
* the tracked `devcontainer.json` is never edited locally.

The recipes find `.env` in the main worktree (`git rev-parse --git-common-dir`, made absolute with `cd ... && pwd` because it returns a relative `.git` inside the main checkout) and never `source` the file. They take the last uncommented `GH_TOKEN=` line, keep everything after the first `=` (`cut -d= -f2-`), and strip a trailing `\r` (CRLF files from a Windows host) and optional surrounding quotes. They pass the token only to the `gh` and `git` processes they start. Git authenticates through a per-command helper, `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push ...`, with nothing written to `~/.gitconfig` (which VS Code replaces anyway, see `tpl-015`) or `/etc/gitconfig`. If `.env` has no token, the recipes fall back to a `GH_TOKEN` already in the environment, which keeps Tier 1 setups working.

This isn't a hard boundary: an agent can still read `.env`. `Read(./.env)` and `Bash(cat .env*)` join the deny list in `.claude/settings.json` as a soft guard. The matching `agy` rules (`command(cat .env)`) live in the base image (`agent-container-init.sh`), so adding them needs an image version bump and a human rebuild. They are a separate base-image task, bundled with the next image bump, and the rest of this spec doesn't wait for it. The `herdr-start` self-test (ADR-0010) keeps passing unchanged, and the ADR-0010 host settings remain required, so agents never hold the human's account-wide sign-in.

### 4.2 Server-side preconditions (human, once per project via `just setup-github`, 4.9; partly verified by the recipes)

* Ruleset on `main`, already in place: pull request required, `non_fast_forward`, `deletion`, required checks, **no bypass actors**.
* **Add** `Completed tasks carry the approved tag` to the required status checks, so the ADR-0006 guard is enforced and not just reported.
* **Add** a tag ruleset for `refs/tags/base-image/v*` that blocks updates and deletion. Contents-write could otherwise move or delete version tags (ADR-0007). Creation stays allowed, because the human creates tags with the same account identity (residual risk in 4.7).
* **Enable** "Automatically delete head branches" in the repository settings, so merged branches disappear from GitHub without agents deleting remote branches.

**What `just publish` verifies before every push**, using `gh api repos/{owner}/{repo}/rules/branches/main` (needs only Metadata read): active `pull_request`, `non_fast_forward` and `deletion` rules, and a `required_status_checks` rule that lists `Completed tasks carry the approved tag`. If any is missing, or the API is unreachable, it refuses to push and prints the Tier 0 host commands.

**What it can't verify:** that endpoint returns the flattened rules only, not `bypass_actors`, which needs Administration read. A ruleset that lets repository admins bypass would pass the check while the token, acting as an admin, could bypass every rule. Bypass actors are therefore guaranteed only by `just setup-github`, which writes `bypass_actors: []` and reads it back (4.9). The check also ignores classic branch protection: this design uses rulesets only.

### 4.3 New and changed recipes (`justfile` / `scripts/task-workflow.sh`)

All recipes are idempotent and never force-push. `publish`, `pr-status` and `reopen` refuse on `main`/`master`. `sync-main`, `pick`, `start-task` and `cleanup-merged` run from the main checkout. Only `reopen` writes task state after publication (4.4); `publish` and `pr-status` never do.

**Exit codes, shared by all recipes:** 0 for success; 1 for an error; 2 for "idle", meaning nothing to do, waiting on the human, or the PR cap is reached; 3 for "needs host" (Tier 0 or a workflow-file push).

* **`just sync-main`**: `git fetch --prune origin`, then fast-forwards local `main` to `origin/main`.
  * If `main` is checked out in any worktree (`git worktree list --porcelain`), it runs `git merge --ff-only origin/main` there. It requires no staged or unstaged changes to tracked files first; untracked files are fine unless Git itself refuses.
  * If `main` is checked out nowhere, it moves the ref locally to the `origin/main` it just fetched, with no second fetch: `git update-ref -m "sync-main: fast-forward to origin/main" refs/heads/main <target> <old>`, where `<target>` is read once and `<old>` is the current value, or empty when `refs/heads/main` doesn't exist yet. The old-value check makes the update atomic, and the divergence check below guarantees it is a fast-forward.
  * It refuses on divergence and never creates a commit on `main`.
  * **Fetching** goes through the library (`agh_fetch` in `scripts/agent-github.sh`), like pushing. The first attempt is tokenless and runs with `credential.helper` cleared, so a public origin is fetched anonymously and no helper configured elsewhere (for example VS Code's in `/etc/gitconfig`) can answer for a private one. Only if origin asks for a credential does it check for an HTTPS `origin` and retry with the token as in 4.1. Git's output is shown with the token masked when one is loaded. Without a token, a private origin gives exit 3 with the host commands.
* **Offline option (`--offline`)** for `start-task` and `pick`: it skips `sync-main` and prints a warning that keeping `main` fresh is the human's job (the host ran `git pull --ff-only`). It exists for a private repository without a token (Tier 0), where `sync-main` can't fetch and would otherwise always stop with exit 3. It is never chosen automatically. Even offline, both recipes `cd` to the main checkout and require `refs/heads/main` to exist, which `sync-main` otherwise ensures. The flag comes first: `just start-task --offline <id> [<base>]`, `just pick --offline`.
* **`just start-task [--offline] <id> [<base>]`**: precondition is a fresh `main` (it runs `sync-main`, unless `--offline`).
  * It creates the worktree `.worktrees/task-<id>` on `task/<id>-<slug>` from `main`, or from `<base>` when given, for example `origin/dependabot/...` for `tpl-013`. The task file names the base in prose, and the Worker or Captain passes it.
  * It links `.claude/skills` with the same non-fatal warning as `agent-container-init.sh`, because the link can fail on a Windows host without Developer Mode.
  * If the worktree already exists on that branch, it reuses it and prints its path. If the branch exists without a worktree, it attaches one. If the branch is checked out elsewhere, it refuses.
  * It prints the worktree path. Claiming stays in `work-task`.
* **`just pick [--offline]`**: replaces ad-hoc `taskmd next` for agents. It runs `sync-main` (unless `--offline`), then walks **every** unblocked `pending` task in `taskmd`'s priority order, not only the first, and returns the first one that passes all filters. It skips:
  * tasks tagged `human`;
  * tasks already in flight: a local or remote `task/<id>-*` branch, or an open PR from one;
  * tasks whose `touches:` overlap the `touches:` of any in-flight task, read from the task file on that task's branch, so two open PRs never edit the same paths. Overlap is path-prefix-aware: `scripts/` overlaps `scripts/task-workflow.sh`, and equal paths overlap;
  * in `AgenticWork_Base`, tasks without the `template-maintenance` tag, replacing `just next-template`.

  It also stops while **2** agent PRs are open. Agent PRs are open PRs from this repository (not forks) whose head branch matches `task/*`; `plan/*`, `fix/*`, Dependabot and human PRs don't count. When nothing is eligible it exits 2 with the reason, for example "next step needs the human: tpl-014" or "2 agent PRs open; waiting for a merge".
* **`just publish [<id>]`**: Worker, after `just record-verdict <id> complete`; or Captain, for a `plan/*` or `fix/*` branch without an id. It checks:
  * the branch is `task/*`, `plan/*` or `fix/*`;
  * for task branches, the task is `completed` with `approved`;
  * the tree is clean and a token is available (4.1);
  * `origin` is an HTTPS GitHub URL, because the credential helper only applies to HTTPS (an SSH `origin` fails with a hint to switch it);
  * the 4.2 rules are verified;
  * the gate (`just check`, or `just check-template` in `AgenticWork_Base`) has passed. *(Amended 2026-12-30, decided by the human: if the review changed nothing, the gate isn't repeated.)* `just handoff` and `just publish` record a pass as gate and commit in the worktree's git directory, and every run deletes the old record first, as `just reopen` does. For a task branch, `publish` relies on the record if it names the same gate and an ancestor of `HEAD` without a merge in between, from which `HEAD` differs only in the task's own file and worklog; on `plan/*` and `fix/*` branches it must name `HEAD` itself. It then runs only `just validate-tasks`. In every other case it runs the gate, which for `fix/*` Fast Lane branches is the only automated run before the push that a recipe enforces. The record saves time and proves nothing against an agent that forges it; CI is the independent run.

  Then it pushes with `git push -u origin <branch>` (no `--force`) and opens a draft PR, or reuses the **open** PR for that branch (`gh pr list --head <branch> --state open`). A closed PR is never reused. The PR is titled from the task title; `plan/*` and `fix/*` branches without an id use the subject of the branch's first commit. When it reuses an open PR, it rewrites the body (REST `PATCH` on the PR, because `gh pr edit` needs the `read:org` scope) so the round summary and the Gate changes list match the pushed head. Its body links the task file and spec, summarizes the worklog's review rounds, and has a **Gate changes** section listing any changed files under `justfile`, `template.just`, `scripts/`, `tests/`, `.github/`, `.githooks/`, `.agents/` and `.claude/settings.json`, because a PR can weaken the checks that run on it (4.7). It prints one envelope line: `[PR:OPENED] task=<id> branch=<b> pr=<url>`.
* **`just pr-status [<id>] [<minutes>]`**: watches the checks of the PR's **current head commit**.
  * It polls `gh pr view --json headRefOid,statusCheckRollup,mergeable` every 30 seconds. It first waits up to 3 minutes for checks whose commit is the local `HEAD`, so it never reports on a previous push's checks or fails before Actions has started.
  * The timeout defaults to 50 minutes, above the 45-minute `base-image.yml` job timeout.
  * `mergeable: UNKNOWN`, normal right after a push, means GitHub is still computing; it keeps polling.
  * It prints one envelope line:
    * `[CI:GREEN]`, only when `headRefOid` equals the local `HEAD`, **every required check name** from the branch rules (4.2) is present for that commit, every check passed or was skipped, and `mergeable` is `MERGEABLE`. A fast job finishing before another workflow registers its check is therefore not green. It then marks the PR ready for review with `gh pr ready` (Decision D3).
    * `[CI:RED] failed=<names>`, followed by the tail of the failed jobs' logs (`gh run view --log-failed`), so the Worker needs no `gh` of its own.
    * `[PR:CONFLICT]`, when GitHub reports `mergeable: CONFLICTING`. Conflict is checked before green, so a conflicting PR stays a draft even when its checks pass.
    * `[CI:TIMEOUT]`, including when no checks started within the grace period.
  * It also prints review comments and change requests written by the repository owner's login. Comments from other accounts are counted but not shown (4.10).
* **`just reopen <id> "<reason>"`**: takes a published task back into the loop after red CI, a conflict, or human-requested changes. Like the other task-state recipes, it runs the ADR-0011 `require_git_identity` check before changing `tasks/`. It reads the last handed-off round `N` from the task's worklog.
  * If `N` < 3: it sets `in-progress`, removes `approved`, logs the reason (with the failed run URL when there is one), and commits `tasks/`. If the PR is ready, it converts it back to a draft (`gh pr ready --undo`). It prints `[TASK:REOPENED] task=<id> next_round=<N+1>`.
  * If `N` = 3: there is no round 4, so it sets `blocked` instead, removes `approved`, logs the reason, commits, and pushes (fast-forward only), so the PR no longer shows `completed` and `approved`. It converts the PR to a draft, comments the reason on it, and prints `[ESCALATE:BLOCKED]`. If the push fails (Tier 0, or the branch changes `.github/workflows/`), it keeps the local commit, prints the host push and comment commands, and exits 3.
* **`just close-superseded <id> <pr>`**: closes a PR with a comment pointing at the task's PR, but only when the task file names that PR number. This replaces an ad-hoc `gh pr close`.
* **`just cleanup-merged`**: for every local `task/*`, `plan/*` or `fix/*` branch, it acts only when GitHub reports a **merged** PR whose `headRefOid` equals the local branch tip, and no open PR exists for the branch. Then it:
  * removes its worktree (`git worktree remove`, never `--force`). A dirty worktree, or the worktree containing the caller's current directory, is reported and kept;
  * deletes the local branch with `git branch -D`. That is needed for squash merges, which `git branch -d` doesn't see as merged, and is safe only because the SHA matched;
  * deletes the remote branch if it still exists and still points at that same SHA;
  * runs `git fetch --prune` in the Reviewer clone and deletes its local branches whose upstream is gone;
  * runs `git worktree prune`.

  A branch whose tip differs from the merged PR's head, for example a reused branch name with new commits, is skipped with a warning. Branches whose PR is open, closed-unmerged, or missing are listed and left alone. It always runs **inside the container**, because worktrees record container paths (`herdr-orchestrate`).

### 4.4 Worker lifecycle (skills: `work-task`, `review-task`, `herdr-orchestrate`, `plan-tasks`)

1. `just cleanup-merged`, then `just pick`, unless the Captain assigned an id. Exit 2 from `pick` means the pair stops and reports the reason.
2. `just start-task <id> [<base>]`, then claim in the worktree (unchanged). A Worker **always** works in its own worktree, even when it runs alone, because the main checkout is the host's bind-mounted working tree, and switching branches there switches the host's checkout too.
3. TDD, `just handoff`, review rounds, `just record-verdict` (unchanged).
4. On `[REVIEW:APPROVED]`: `just record-verdict <id> complete`, `just publish <id>`, then `just pr-status <id>`.
5. On `[CI:RED]` or `[PR:CONFLICT]`: `just reopen <id> "<reason>"`.
   * After `[TASK:REOPENED]`, the Worker fixes test-first, or merges `origin/main` into the branch for a conflict. It then hands off the next round, and after approval runs `complete`, `publish` and `pr-status` again. That round counts toward the 3-round circuit breaker.
   * After `[ESCALATE:BLOCKED]`, the Worker stops and reports to the human.
6. On `[CI:GREEN]`, the PR is marked ready and the Worker reports the PR URL to the Captain or human. It may continue with step 1 for the next task (Decision D4). `pick`'s PR cap and `touches:` filter keep the open PRs independent.
7. If the human requests changes on the PR, the Worker returns to that task's worktree and runs `just reopen <id> "<summary of the request>"`. That converts the PR back to a draft, and the next review round proceeds as in step 5.

The Reviewer is unchanged, apart from `just cleanup-merged` pruning its clone. It never pushes and never needs the token.

### 4.5 Captain (single dispatcher, ADR-0006 Decision 2)

* **With parallel pairs:** the Captain pane runs `just cleanup-merged` and `just pick` repeatedly, using `taskmd tracks` for conflict-free tracks, and assigns explicit ids. Workers don't self-pick.
* **With a single pair:** the Worker may self-pick with `just pick`. That is allowed today for a standalone Worker, and `pick`'s in-flight filter makes it safe across sessions.
* **Plan branches:** the Captain publishes `plan/*` branches with `just publish` (draft PR). The human approves and merges them as today.
* **Superseded PRs:** a task that replaces another PR, for example a Dependabot PR, names it in its task file, and the Worker closes it with `just close-superseded`.

### 4.6 Fallback in Tier 0

Without a token, or when the 4.2 check fails, `publish`, `pr-status`, `reopen`'s GitHub steps, `close-superseded` and the remote parts of `cleanup-merged` print the exact host commands and exit 3. `sync-main`, `start-task`, `pick` and the local part of `cleanup-merged` still work, read-only against a public remote. Against a private remote, `sync-main` exits 3 with the host commands; after the human pulls on the host, `start-task --offline` and `pick --offline` carry on without fetching. `cleanup-merged` never fetches `origin` itself, so its ancestry check against `origin/main` as last fetched works in both cases. Without the API, `cleanup-merged` removes only branches that `git merge-base --is-ancestor` shows are contained in `origin/main`. That covers merge-commit merges, which this repository uses; squash-merged branches are listed for the human.

### 4.7 The merge boundary and residual risks (Decision D1)

A token with `Contents: write` and `Pull requests: write` **can** merge a PR whose required checks pass, because the ruleset requires 0 approvals. You can't approve your own PR, and the token acts as the human's account. Two options:

* **A, recommended now.** A soft boundary: `gh pr merge` stays denied in `.claude/settings.json` and the `agy` deny list, and skills and `AGENTS.md` forbid merging. ADR-0012 records the residual risks:
  * **Merging.** A prompt-injected agent that reads the token from `.env`, or anyone holding a leaked token, can merge a PR into `main` through the API. A CLI deny list doesn't stop `curl`, and an external attacker has none.
  * **Weakened checks.** Every required check runs scripts from the PR's own checkout (`justfile`, `template.just`, `scripts/task-workflow.sh`, `tests/`). A PR can therefore weaken the checks that gate it, or simply add the `approved` tag, without the Workflows permission. The required checks prove the PR is consistent with itself, not that it was reviewed. The PR body's **Gate changes** section (4.3) points the human at such edits.
  * **Bounds.** The token can't push to `main`, rewrite its history, change rulesets, or change workflow definitions (triggers, `permissions:`, secrets access, pinned actions). An unwanted merge is undone with a revert PR.
* **B, upgrade path.** Agents use their own GitHub identity: a machine user or a GitHub App installation token. The ruleset then requires 1 approving review, and the human's approval is the hard merge gate. This needs a second account or an App and changes the token setup, so it stays out of scope.

Other residual risks, recorded in ADR-0012:

* **Tag squatting.** The tag ruleset protects existing `base-image/v*` tags, but the token can still create a new one, for example a bogus `base-image/v0.2.5`. With no bypass actors, the human has to relax the ruleset briefly to delete it. Tags don't trigger workflows here, so the harm is a misleading tag, which the human checks before building (`tpl-014`-style tasks).
* **Bypass actors.** As 4.2 explains, `publish` can't see them. They are kept empty by `setup-github` only.

### 4.8 Decisions for the Human Gate

| Id | Decision | Recommendation | Alternative |
| :--- | :--- | :--- | :--- |
| D1 | How hard the merge boundary is (4.7) | A: soft boundary, residual risks recorded in ADR-0012 | B: agent identity plus 1 required approval (later upgrade) |
| D2 | Workflows permission on the token | None: workflow-touching branches need one human push | Grant it, so agents can push CI changes, reviewed only by the human at merge |
| D3 | PR state after green CI | Mark ready for review (`gh pr ready`), so "draft" means the agent is still working | Leave it as a draft; the human marks it ready |
| D4 | Continue before merge | Yes: the Worker picks the next eligible task once its PR is ready, with at most 2 open agent PRs and no `touches:` overlap between them | Stop after each PR until the human merges |
| D5 | Where the token lives (4.1) | `.env`, read only by the recipes; no pane has it in its environment | `runArgs --env-file` puts it in every pane, and the tracked line must be uncommented locally |

### 4.9 `just setup-github`: one command for the per-project GitHub setup (human, on the host)

GitHub doesn't copy rulesets or repository settings to repositories created from a template, so every project needs the 4.2 setup. The VS Code settings are per host, not per project. Everything except the token can be done through the API, so one host-side command replaces the manual clicks.

* **Entry points:** `scripts/setup-github.sh`, wrapped by `just setup-github [--dry-run]`. The script needs only `bash`, `git` and `gh`, so it also runs from Git Bash on a Windows host without `just`. There is no PowerShell twin, so there is nothing to drift.
* **No local JSON parsing:** `gh`'s `--jq` filters API responses only. The script sends the local files as request bodies with `gh api --input` and never parses them. It holds a small hardcoded map of `(file, ruleset name, target)`, which bats checks against the tracked files, and it reads required check names from the API's read-back of each ruleset.
* **Where it runs:** on the host, with the human's own `gh` login, which must have admin rights on the repository. It refuses inside the container (`AGENTIC_WORK_CONTAINER=1`): the agents' token deliberately has no Administration permission, and the human's admin login never enters the container.
* **Source of truth:** ruleset definitions are tracked files, so changes to them go through PRs like any other change. Rulesets are additive on GitHub, so the template-only rules live in their own files, and `just init-project` only has to delete files (ADR-0007's delete-only pattern).
  * `.github/rulesets/main.json`: named exactly `PRs for main`, so the first run updates the existing ruleset instead of adding a second one. It holds the `deletion`, `non_fast_forward` and `pull_request` (0 approvals) rules, `bypass_actors: []`, and the required checks `Workflow & Tooling Checks` and `Completed tasks carry the approved tag`, pinned to the GitHub Actions app (`integration_id: 15368`) so another app can't satisfy them.
  * `.github/rulesets/template-main.json`, **template only**: a second ruleset on `main` requiring `Base Image Pin & Version Checks` (from `template-ci.yml`), also pinned to `15368`.
  * `.github/rulesets/template-base-image-tags.json`, **template only**: blocks updates and deletion of `refs/tags/base-image/v*`.
  * The script applies `template-*.json` only when `.agentic-template` exists, and `just init-project` deletes them.
* **Behaviour:**
  1. It resolves `owner/repo` from `gh repo view` and confirms the login has admin rights. If not, it stops before changing anything.
  2. It lists the repository's rulesets (`GET .../rulesets`, which returns ids, names and targets but no rules) and looks each tracked file up by the name and target in its map. A missing ruleset is created (POST, reported `created`); an existing one is replaced by id (PUT `.../rulesets/{id}`, reported `applied`). PUT is idempotent, so re-running converges without the script comparing JSON itself. Rulesets with other names are never modified or deleted.
  3. After each write, it reads the ruleset back by id (`GET .../rulesets/{id}`) and checks with `--jq` that `enforcement` is `active` and `bypass_actors` is empty. If not, it fails loudly.
  4. It enables `delete_branch_on_merge` on the repository (PATCH), unless that is already set.
  5. It warns about any required check name, taken from the read-back, that has never reported a result on `main`'s latest commit, because a typo there would block every PR. In `--dry-run`, a ruleset that doesn't exist yet has no read-back, so this warning is skipped for it.
  6. Finally, it prints the token instructions: the permission table from 4.1, the restriction to this single repository, the 90-day expiry, the `.env` step, and the link to GitHub's fine-grained token page. Fine-grained tokens can only be created in the web UI, so this one step stays manual. The script never reads, asks for, or stores a token.
  7. With `--dry-run`, it fetches each existing ruleset by id and prints the server's version (projected with `--jq` to the fields the files set) next to the tracked file, says whether it would create or apply each one, and makes no write calls.
* **Plans without rulesets:** on a private repository on GitHub Free, the rulesets API returns 403. The script still applies the repository setting, then explains that the project stays on Tier 0 and exits 3. `just publish` reaches the same conclusion by itself (4.2).
* **Onboarding:** `tasks/001-configure-project-toolchain.md` gains a step after `just init-project`: run `just setup-github` on the host, create the token as printed, and put it in `.env`. The step is marked as a human action.

### 4.10 Untrusted input (ADR-0008 revisit trigger)

The repository is public, so anyone can open issues and PRs. ADR-0008 makes egress filtering mandatory before autonomous runs process **untrusted external inputs**. This design stays below that trigger:

* Agents act on task files from `main` and on their own branches only.
* Recipes show the agents check names, logs from this repository's own workflows, and comments by the repository owner's login (4.3). They don't show issue, PR or comment text by other accounts.
* A task based on an outside branch, for example a Dependabot PR, exists only because the Captain planned it and the human merged that plan. The base is passed explicitly to `start-task`.

If agents ever need to triage external issues or PRs, that is the ADR-0008 trigger and needs its own ADR.

## 5. Edge Cases & Failure Modes

| Scenario | Expected Behavior |
| :--- | :--- |
| No token (Tier 0) | `publish`, `pr-status`, `reopen`'s GitHub steps and `close-superseded` print the host commands and exit 3. Local recipes work. |
| `main` not protected, approval guard not required, rules API unreachable, or the token lacks Metadata read | `publish` refuses to push (fail closed) and prints why and the Tier 0 commands. |
| `origin` uses SSH | `publish` refuses with a hint to switch `origin` to the HTTPS URL. |
| Branch changes `.github/workflows/` and the token has no Workflows permission | GitHub rejects the push. `publish` detects that error, prints "needs host push (workflow files changed)", and exits 3. The human pushes once and the Worker continues from `pr-status`. |
| `main` moved after the branch was cut | No action needed (strict status checks are off). On `[PR:CONFLICT]`, the Worker runs `reopen`, merges `origin/main` into the branch, and runs a review round. |
| `pr-status` runs right after a push | It waits up to 3 minutes for checks on the new head commit and never reports the previous commit's results. |
| CI red after publish, rounds left | `reopen` takes the task to the next round (4.4 step 5). |
| CI red after round 3 | `reopen` sets `blocked`, pushes that commit so the PR no longer shows `completed`, comments, and escalates with `[ESCALATE:BLOCKED]`. |
| Human requests changes on a ready PR | `reopen` converts it back to a draft and starts the next round, or blocks after round 3. |
| `pr-status` times out, including a `base-image/**` PR | The default 50 minutes covers the 45-minute image build. On timeout it prints `[CI:TIMEOUT]`, leaves the PR as a draft, and the Worker reports to the human. |
| An open PR already exists for the branch | `publish` reuses it, pushes new commits (fast-forward only), and prints the same envelope. A closed PR is never reused; a new one is opened. |
| Two Workers pick the same task | `pick` skips tasks with a `task/<id>-*` branch or an open PR. A residual race between two `pick` calls before either pushes is avoided by having a single Captain with parallel pairs. |
| Next eligible task overlaps an open PR's `touches:` | `pick` skips it and returns the next non-overlapping task, or exits 2. |
| Only `human` tasks remain, or 2 agent PRs are open | `pick` exits 2 with the reason. The pair stops. |
| Worktree dirty during cleanup, or it is the caller's current directory | Left in place and reported. Never `--force`. |
| A branch name was reused after its PR merged | `cleanup-merged` sees the tip differ from the merged PR's head, skips the branch, and warns. |
| PR closed without merge | `cleanup-merged` leaves the branch and worktree and lists them for the human. |
| `start-task` for a worktree that already exists | Reuses it on the expected branch, and refuses if the branch is checked out elsewhere. |
| `.claude/skills` link fails (Windows host without Developer Mode) | `start-task` warns and continues, as `agent-container-init.sh` does. |
| `main` checkout has tracked changes during `sync-main` | Refuses and names the files. |
| Private remote, no token (Tier 0) | `sync-main` exits 3 with the host commands. After the host pulls, `start-task --offline` and `pick --offline` work and warn that freshness is the human's job. |
| Tokenless fetch with a credential helper configured elsewhere | The helper is cleared for that attempt, so it can't authenticate; a private origin falls through to the token or to exit 3. |
| `--offline` from a linked worktree or another directory | The recipe still works from the main checkout and refuses if `refs/heads/main` is missing. |
| Token expired or revoked | `gh` fails with 401. Recipes report "token invalid or expired, see `.env.example`" and fall back to Tier 0 output. |
| Token leaks (ADR-0008 egress) | Blast radius: this repository's non-`main` branches and PRs, creating new tags, and **merging PRs whose required checks pass into `main`**. It can't push to `main` directly, change rulesets, or change workflow files. Runbook: revoke the token, check `main`'s recent merges, the branches, PRs and tags, revert anything unwanted, and rotate the token. |
| A ruleset gains a bypass actor through the UI | `publish` can't see it (4.2). The next `setup-github` run resets `bypass_actors` to empty. |
| Derived project from the template | Starts on Tier 0. It gets Tier 2 only after the human runs `just setup-github` and adds a token, which `publish` verifies. |
| `setup-github` run inside the container | Refuses with "run on the host with your own `gh` login (needs admin)". |
| `setup-github` without admin rights, or `gh` not logged in | Stops before any write and says which login it found. |
| `setup-github` on a private GitHub Free repo | Applies `delete_branch_on_merge`, explains that rulesets need a public repo or a paid plan (Tier 0 stays), and exits 3. |
| A required check name in a ruleset file has never run | The ruleset is still applied, with a loud warning naming the check, because a typo there blocks every PR. |
| Ruleset edited by hand in the GitHub UI | The next `setup-github` replaces it with the tracked definition. `--dry-run` shows both versions first. |

## 6. Architecture & ADR Impact

* **New ADR:** `docs/adr/0012-agent-published-draft-prs.md` (Accepted). It amends ADR-0005 (Tier 2 becomes the mode when preconditions are verified mechanically, the token is read only by recipes, and the Workflows and Administration permissions are excluded) and ADR-0006 (Workers publish after completion, mandatory worktrees, `pick`, `reopen`, post-merge cleanup). On acceptance, ADR-0005 and ADR-0006 get "amended by ADR-0012" status notes.
* `AGENTS.md` §3 and §6, the `work-task`, `review-task`, `herdr-orchestrate` and `plan-tasks` skills, `README.md` (Quick Start and Workflow), `explainer/index.html` (workflow diagram and recipe table), `.env.example` (Tier 2 permission table and the `.env`-only delivery), `.claude/settings.json` (`.env` reads), and `tasks/README.md` are updated to match.
* The `agy` `.env` deny rules change `base-image/agent-container-init.sh`, which needs an image version bump and a human rebuild. They become a separate base-image task bundled with the next bump, not part of this spec's other tasks.
* `docs/architecture.md` is still the template placeholder in this repository, so there is no change there.
* `just init-project` keeps ADR-0012 (it describes machinery derived projects use). It deletes `docs/specs/0001-agent-published-prs.md` as template history, keeping `docs/specs/0000-template.md` and `docs/specs/README.md`. It deletes `.github/rulesets/template-*.json` and edits no file.
* `tasks/001-configure-project-toolchain.md` gains the `just setup-github` onboarding step (4.9).

## 7. Acceptance Criteria

* [ ] With a valid Tier 2 token in `.env` and the 4.2 rules in place, a single pair completes a template task end to end with no human step before the merge: `pick`, `start-task`, claim, review, `complete`, `publish` (draft PR), and `pr-status` marking it ready on green CI.
* [ ] No agent pane has `GH_TOKEN` in its environment when the token is in `.env`; only recipe-started `gh` and `git` processes receive it.
* [ ] After the human merges, `just cleanup-merged` removes the task's worktree, local branch, remote branch (if still present) and stale Reviewer-clone branch, and leaves unmerged work, reused branch names and the caller's own worktree untouched.
* [ ] `just publish` refuses to push when the token is missing, `origin` is not HTTPS, or `main` lacks the required rules (tested with a stubbed `gh`). It never pushes `main`, never force-pushes, never commits task state, and never reuses a closed PR.
* [ ] `just pick` never returns a `human` task, an in-flight task, a task whose `touches:` overlap an in-flight task, or (in `AgenticWork_Base`) derived-project task `001`. It considers tasks beyond the first unblocked one, and exits 2 at the 2-PR cap.
* [ ] `just pr-status` reports only on the PR's current head commit and survives the startup window after a push.
* [ ] A red CI run, a conflict, or a human change request goes through `just reopen`: the next review round counts toward the circuit breaker, and after round 3 the task ends `blocked` on the pushed branch.
* [ ] Tier 0 behaviour is unchanged: without a token, every recipe that needs GitHub prints host commands and exits 3.
* [ ] `just setup-github` on the host creates or applies the tracked rulesets, reads back empty `bypass_actors`, and enables `delete_branch_on_merge`. A second run creates nothing new, `--dry-run` makes no write calls, and the script refuses inside the container. It applies `template-*.json` only in `AgenticWork_Base`, and never touches rulesets with other names or handles a token.
* [ ] In a fresh derived project, `just init-project` followed by `just setup-github` and the printed token steps is the whole per-project GitHub setup, and task `001` describes it.
* [ ] ADR-0012 is accepted, and `AGENTS.md`, the skills, `README.md`, `explainer/index.html` and `.env.example` describe the same lifecycle.
* [ ] `just check-template` passes.

## 8. Verification Plan

* **`bats`** (temp repos, with a stub `gh` on `PATH` that records calls and returns canned JSON; real `git` and `taskmd`):
  * `sync-main`: fast-forward when `main` is checked out in the main checkout, in another worktree, or nowhere (the last with a single fetch and `update-ref`, including the reflog message and a missing `refs/heads/main`); refusal on divergence and on tracked changes.
  * `agh_fetch`: the tokenless attempt clears `credential.helper` (a stub helper is never called); the HTTPS check only on the token retry, so local-path remotes in fixtures still work; masked output with and without a loaded token.
  * `start-task`: worktree path, skills link and its non-fatal failure, explicit base, reuse of an existing worktree, refusal when the branch is checked out elsewhere; `--offline` skips the fetch, warns, works from another directory, and refuses without `refs/heads/main`.
  * `pick --offline`: no fetch, the same warning.
  * `pick`: the `human`, in-flight, `touches:` overlap and `001` filters; a later task chosen when the first is filtered; the 2-PR cap counting only `task/*` heads; exit 2 messages.
  * Token delivery: the token is read from `.env` without sourcing it (a `.env` containing `$(...)` runs nothing); CRLF line endings, quotes, comments and `=` inside the value are handled; it works from a linked worktree; it reaches the stub `gh` and the credential helper but not the recipe's caller environment.
  * `pick`'s overlap check: a directory prefix overlaps a file under it, and unrelated paths don't.
  * `publish`: all refusals including the SSH remote; the push target and the absence of `--force`; reuse of an open PR and not a closed one; the body rewritten on reuse; the title fallback for `plan/*` and `fix/*`; the envelope; the Gate changes section; no commit after completion; the workflow-file push rejection.
  * `pr-status`: green, red, conflict and timeout outputs; checks of an older head SHA ignored; not green while a required check is missing or `mergeable` is `UNKNOWN`; conflict wins over passing checks; the startup grace period; `gh pr ready` only on green; comments by other accounts not shown.
  * `reopen`: the identity precheck; rounds 1–2 back to `in-progress` and the PR back to a draft; round 3 to `blocked` with a push and a comment; a failed push keeps the commit and exits 3.
  * `cleanup-merged`: squash-merged branch removed when the SHA matches; reused branch name skipped; dirty worktree and the caller's worktree kept; open and closed PR branches untouched; Tier 0 ancestry-only mode.
  * `setup-github`: refusal in the container and without admin; create and apply paths by id; read-back failure on a non-empty `bypass_actors`; `--dry-run` with no write calls; the 403 private-repo path with exit 3; `template-*.json` only with `.agentic-template`; other rulesets untouched; no token in its output or calls. The tests also check that every ruleset file is valid JSON (`just check` already validates JSON), that the script's `(file, name, target)` map matches the tracked files, that `main.json` is named `PRs for main`, and that every required check name matches a job `name:` in `.github/workflows/`.
* **`init-project` bats:** extend the existing tests to check that `.github/rulesets/template-*.json` and spec 0001 are deleted, and that `docs/specs/0000-template.md`, `docs/specs/README.md` and `main.json` remain.
* **Live dry run (human):**
  * Run `just setup-github --dry-run`, then `just setup-github` on the host, and confirm that a second run creates nothing new and the repository still has one ruleset per tracked name. Create the token as printed, start a pair, let it run one small template task to a ready PR, merge, and confirm `cleanup-merged` leaves only `main`.
  * Confirm the tag ruleset by attempting `git push origin :refs/tags/base-image/v0.2.2` through the recipe's credential helper. It must be rejected.
  * Confirm `gh pr merge` is denied by the agent CLI settings, and that `env | grep GH_TOKEN` is empty in the Worker and Reviewer panes.
