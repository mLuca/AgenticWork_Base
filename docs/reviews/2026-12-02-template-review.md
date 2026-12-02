# AgenticWork Base — Repository Review

* **Date:** 2026-12-02
* **Scope:** Whole repository at `main` (`41103e0`), base image `0.2.0`
* **Method:** Static read of every tracked file. Docker was not running on the review machine, so nothing was built or executed. Findings that depend on runtime behaviour are marked **(verify)**.

---

## 0. What this repository is

AgenticWork Base is a **GitHub template plus a shared DevContainer base image** for running autonomous coding agents (`claude`, `codex`, `agy`) on a project in a controlled way. It is a workflow product, not an application: there is no product code. The repository contains:

1. **A sandbox.** A layered DevContainer (`base-image/Dockerfile` → `.devcontainer/Dockerfile`) with no runtime `sudo`, per-project auth volumes, and agents allowed to run with permissions skipped *because* the container is treated as the boundary.
2. **A process.** Spec → human approval → `taskmd` task DAG → human approval → Worker implements with TDD → a Reviewer on a *different* model reviews in fresh context (maximum 3 rounds) → a human merges. The process lives in `AGENTS.md` and five repo skills in `.agents/skills/`.
3. **An orchestration layer.** `scripts/herdr-start.sh` opens a Herdr terminal-multiplexer workspace with `worker`, `reviewer` and `monitor` panes, and the agents message each other through `herdr agent prompt`.
4. **Durable memory in Git.** `docs/architecture.md`, append-only ADRs, specs, and task files plus worklogs, so context survives between agent sessions.
5. **Supply-chain and CI hygiene.** Pinned and checksummed tools, a digest-pinned Ubuntu image, SHA-pinned Actions, Dependabot, and a CI check that forces a `VERSION` bump when the image changes.

In one sentence: it is a reusable way to let several AI coding agents work semi-autonomously on a project, with isolation, review and human gates built in, and every decision recorded in Git.

---

## 1. Concept

### What has been done right

* **Honest security model.** ADR-0005 is the best document in the repo. It names the soft guards (`AGENTS.md` rules, CLI deny lists, the `pre-push` hook) as soft, and it names **credentials** as the only hard boundary. The token tiers (0, no token; 1, read-only; 2, draft PRs only with server-side protection) follow from a real `403` the author hit on GitHub Free. Many agent setups claim a deny list is a security control. This one does not.
* **Human gates in the right places.** Spec approval, plan approval and merge are human. Everything between them is automated. This is the right split for current agent reliability.
* **Cross-model review in fresh context.** Pairing different CLIs and models (for example `claude` as Worker and `codex` as Reviewer) reduces correlated blind spots. The 3-round circuit breaker prevents endless ping-pong.
* **Approval does not mean completion.** Keeping a task `in-review` plus the `approved` tag until the human merges stops dependent tasks from starting on unmerged code (ADR-0003 §4).
* **Agent-agnostic core with thin adapters.** One `AGENTS.md`, one `.agents/skills/`, and `CLAUDE.md` → `@AGENTS.md`. There is one source of truth instead of three drifting copies.
* **A decision trail you can audit.** Five ADRs that each supersede parts of earlier ones, with stated reasons, show the design was challenged and corrected twice (the "independent review" in ADR-0003 and the "live build" in ADR-0004).
* **Fail loud by default.** The placeholder `just check` recipes `exit 1`, so a fresh project can never report a false green.

### What could be improved

1. **Isolation covers files, not the network.** The container blocks host filesystem access but has unrestricted outbound network access, while agents run with `--dangerously-skip-permissions`, `approval_policy = "never"` and `toolPermission: always-proceed`. A prompt injection (from a dependency README, an issue body, or a fetched page) can send the source code, or the OAuth tokens stored in the `~/.claude`, `~/.codex` and `~/.gemini` volumes, to any host. For a template whose first pillar is "Isolation", this is the largest conceptual gap. Consider an egress allow-list (for example an `iptables`/`ipset` firewall script run at container start that allows only the model APIs, GitHub, and package registries), and document the residual risk in an ADR.
2. **Task state is spread across branches.** Status lives in `tasks/*.md` on whatever branch the Worker has checked out. Consequences:
   * A claim (`in-progress`) is only visible on that task branch. A parallel Worker in another worktree (branched from `main`) still sees the task as `pending`, and `taskmd next`, which `work-task` uses by default, can hand it out twice. The Captain pattern in `herdr-orchestrate` avoids this only if tasks are always assigned by hand.
   * `completed` has to be set *after* the merge, which means another commit on `main`. That conflicts with "never push to `main`", or costs an extra PR per task, and dependents stay blocked until it lands.
   * Options: keep a single status ledger outside the task branches (for example, the Captain's tree on `main` is the only writer of status, and branches never change status), or set `completed` in the final approved commit on the branch so the merge itself completes the task on `main`.
3. **The process is enforced only by instructions.** The handoff protocol (commit `tasks/` before the handoff, include `commit=` and `worktree=`, count rounds from worklog entries) depends on the LLM following Markdown. Nothing checks it. A small `just handoff <id>` recipe (set the status, append the worklog, commit, print the envelope) and a `just verdict <id> approve|changes|block` recipe would turn the protocol into code and make it deterministic.
4. **Template and project concerns are mixed.** Each project created from the template inherits `base-image/`, `base-image.yml` (a weekly image build), Dependabot for `/base-image`, `check-template`, and the 158 KB explainer. GitHub templates copy files once, so every project becomes its own fork of the image source, and template improvements never reach existing projects. The host's `agentic-work-base:<version>` tag is also shared between projects that each carry their own copy of the Dockerfile. The deferred option in ADR-0004 (publish the image to GHCR and pin it by digest) would fix this. Keep `base-image/` only in this repository, and leave projects with just `.devcontainer/` and the workflow files.
5. **Process weight against task size.** Spec → ADR → tasks → three panes is a lot for a one-line fix. `plan-tasks` allows standalone chores, but there is no documented fast lane (for example, a direct task without a spec, a single round of review, or no Herdr). Without one, people tend to bypass the process entirely.
6. **In Tier 0, CI never sees the agents' work before a human gets involved.** Agents cannot push, so CI only runs once the human pushes. That is acceptable, but say so explicitly: the Reviewer's local `just check` is then the only automated gate before the human, and `hadolint` is not part of it (see §3).

---

## 2. Structure

### What has been done right

* **Clear map of sources of truth.** `AGENTS.md §2` gives each location (architecture, ADRs, specs, tasks, skills, justfile) one role and an update cadence.
* **Clean layering.** Tools that every agent needs are in the base image. The language toolchain goes in `.devcontainer/Dockerfile`. Configuration that has to survive volume masking is written at runtime by `agent-container-init.sh`. The script's header comment explains why the work cannot happen at build time.
* **Two skill tiers with an explicit precedence rule.** Nine upstream craft skills are pinned to a commit. Five repo skills replace the upstream planning, subagent and review skills that would conflict with `taskmd` and Herdr. ADR-0001 documents the exclusions.
* **One source of truth for pins.** CI reads tool versions and checksums from the `ARG` lines in the Dockerfile instead of duplicating them (ADR-0004 §5).
* **Line endings handled up front.** `.gitattributes` forces LF on shell scripts, hooks, the Dockerfile and the justfile, and CRLF on `.ps1`. This is essential for a Windows host with a Linux container. Executable bits are set correctly in the index (`100755` on `pre-push`, `post-create.sh`, `herdr-start.sh` and `agent-container-init.sh`).
* **Onboarding as a task.** Task `001` models the workflow it teaches, with a `verify:` block.

### What could be improved

1. **Documentation drift.**
   * `explainer/index.html` still shows Ubuntu 24.04 (lines 928, 1145 and 1172) and base-image versions `0.1.1` and `0.1.2`. The repository is on Ubuntu 26.04 and `0.2.0`. Nothing checks the explainer, and at 158 KB of hand-built JS it will keep drifting. Either generate the version strings from `base-image/VERSION` and the `FROM` line, or add a `check-template` grep for stale versions.
   * The ADR-0004 rationale (git 2.43 lacks relative worktree paths) no longer holds on 26.04, whose git supports `worktree.useRelativePaths`. The clone approach is still fine, but note it in the next ADR, because the parallel-Worker worktree warning ("create and prune from inside the container only") could now be removed.
   * The ADR status lines are getting tangled ("partially superseded by 0003 and 0004, clarified by 0005"). A short "current position" section in `docs/architecture.md` would save readers from reconstructing it.
2. **`AGENTS.md` sets a gate that cannot pass in this repository.** It says no task may reach `in-review` without `just check` passing, but in the template itself `just check` always fails by design. An agent working on the template has no valid gate. Add one line: "In AgenticWork_Base itself, the gate is `just check-template`."
3. **`docs/architecture.md` is a placeholder in the template repository.** That is correct for derived projects, but the template has a real architecture (image layering, volumes, the Herdr topology, task-state ownership) that is currently spread across the README, five ADRs and the explainer. Consider a `docs/template-architecture.md` that task `001` deletes.
4. **No tests for the template's own scripts.** The pre-push hook, `check-image-version-bump`, `herdr-start.sh` and `agent-container-init.sh` contain the trickiest logic in the repository and have no tests. A few `bats` tests, such as feeding stdin lines to the hook and running the version-bump check against a temporary repository, would catch regressions cheaply.
5. **Unverified Herdr API assumptions.** `herdr-start.sh` and `herdr-orchestrate` hard-code the JSON paths (`.result.root_pane.pane_id`, `.result.pane.pane_id`, `.result.panes[]`) and flags (`--until idle --until done`, `--source recent-unwrapped`). The image installs Herdr from an unpinned script, so a Herdr release can break the workflow silently. Pin the Herdr version if its installer supports it, and have `base-image.yml` smoke-test `herdr workspace create` together with the jq paths.

---

## 3. Implementation

### What has been done right

* `base-image/Dockerfile` uses `SHELL ["/bin/bash", "-euo", "pipefail", "-c"]`, verifies `just` and `taskmd` with per-architecture SHA256 checksums, requires exactly one `taskmd` binary in the archive, fetches `superpowers` by commit SHA and fails if any expected skill is missing, and checks that every binary is on `PATH` at build time.
* The build scripts refuse to overwrite an existing version tag without `--force`, so a pinned tag cannot change underneath a project.
* The hook is enabled through `GIT_CONFIG_COUNT/KEY/VALUE` in `containerEnv`, which leaves the host `.git/config` untouched. This is a good fix for the ADR-0003 problem.
* The Reviewer clone lives in `/tmp`, so it writes nothing to the host-visible `.git`, and it falls back to a shared tree with a warning when the repository has no commits.
* `herdr-start.sh` refuses to run without `AGENTIC_WORK_CONTAINER=1`.
* The `herdr-orchestrate` rules are good: wait before prompting, never answer a blocked peer's dialog, and treat a timeout as "maybe sent" and read before retrying.
* CI runs with `permissions: contents: read`, the Actions are pinned by SHA, and the image smoke test checks the user, the marker variable and that `sudo` is absent.

### Likely bugs and risks

Ordered by impact.

| # | Where | Problem | Effect | Suggested fix |
|---|---|---|---|---|
| 1 | `base-image/Dockerfile:26` (`USER_UID=1001`) | Ubuntu 24.04 and later images ship a user `ubuntu` with UID 1000, which is why `dev` is 1001. On a **native Linux or WSL2 (repository in the WSL filesystem)** host whose user is UID 1000, the Dev Containers `updateRemoteUserUID` step skips the remap because the UID already exists ("User with UID exists"). **(verify)** | `dev` (1001) cannot write the bind-mounted workspace, which is owned by 1000. Docker Desktop with a Windows-path repository hides this. | `userdel -r ubuntu` in the base image and use UID 1000, or remove the `ubuntu` user and let `updateRemoteUserUID` work. |
| 2 | `work-task` §1 + `herdr-orchestrate` parallel pattern | Claims are written on the task branch only (see Concept §2). | Two parallel Workers using `taskmd next` can claim the same task. | The Captain assigns tasks explicitly (make this mandatory), or keep a central status ledger. |
| 3 | `agent-container-init.sh:38,61` | `settings.json` and `config.toml` are written only if they do not exist, and they live in persistent volumes. | New deny rules or safer defaults in a later image never reach existing projects. They keep the first version forever, silently. | Merge the managed keys on every start (for example with `jq` for agy), or version the seeded file and reseed when the version changes. |
| 4 | Volume mounts on `~/.gemini`, `~/.claude`, `~/.codex` | A Docker named volume copies in the image's contents only the first time it is used. If a vendor installer puts binaries or runtime files under a mounted directory (`~/.gemini/antigravity-cli` is pre-created, which suggests agy keeps state there), later images cannot update them. **(verify where `agy` installs)** | After a base-image upgrade, a project may keep running the old CLI, or a mix of versions. | Keep binaries under `~/.local` (not mounted), and mount only the auth and config subpaths. |
| 5 | `scripts/herdr-start.sh:96-114` | Not idempotent: every run creates a new workspace and starts a second set of agents. Pane IDs from `jq -r` are not validated, so a changed Herdr JSON shape gives the literal string `null`, and the script continues. | Duplicate Workers acting on the same tree, or confusing failures later on. | Check for an existing workspace with the project label and reuse or refuse. Use `jq -er` and fail on `null`. |
| 6 | Tier 0 + private repository | The container has no GitHub credentials, so it cannot `git fetch` from GitHub. The human merges on GitHub, but the local `main` in the bind mount only moves when the human pulls on the host. `work-task` never says to update `main` before branching, and `review-task` diffs against the clone's `origin/main`, which is the Worker's *local* `main`. | Task branches are cut from a stale `main`. Reviewer diffs include already-merged work, or miss conflicts. | Add "human: `git pull` on the host after each merge" to the merge gate, and have `work-task` check that `main` is not behind before branching (or warn when it cannot tell). |
| 7 | Merge gate (`AGENTS.md §3.4`) | `taskmd set <id> --status completed` after the merge requires another commit on `main`. | Either a direct push to `main` (the thing the guardrails forbid) or an extra PR per task. Dependents stay blocked in the meantime. | See Concept §2: complete the task on the branch at approval, or keep an external ledger. |
| 8 | `.claude/settings.json:10` `Bash(rm -rf /*)` | The wildcard matches *any* absolute path (`rm -rf /tmp/herdr-review/x`, `rm -rf /workspaces/p/build`), while relative and `~` deletions pass. The agy rule `command(rm -rf /)` is not equivalent. | Blocks legitimate cleanup (including the review-clone fallback), and catastrophic deletes such as `rm -rf ~` or `rm -rf .` are not covered. | Replace it with the exact entry `Bash(rm -rf /)`, or drop it. The real protection is the container. |
| 9 | `justfile:65` `validate-json` | `grep -Ev '^\s*//'` removes only whole-line comments. JSONC with a trailing comment (`"x": 1, // note`), `/* */` blocks or trailing commas, all of which are valid in `devcontainer.json`, fails `jq`. | `check-template` fails after a legitimate edit to `devcontainer.json`. | Use a JSONC-aware parser (for example `node -e` with `jsonc-parser`, or `npx --yes json5`). |
| 10 | `justfile:54-59` `lint-shell` | The list of scripts is hard-coded. | A new script is silently not linted. | `git ls-files '*.sh' .githooks/ \| xargs shellcheck`. |
| 11 | `.githooks/pre-push:27` | If the remote tip is not present locally (not fetched yet), `merge-base --is-ancestor` fails, and the hook reports a "force push" that is not one. | Misleading error. Git would reject the push as non-fast-forward anyway. | Check `git cat-file -e "$remote_sha"` first and print "fetch first" when it fails. |
| 12 | `justfile:33` `check-image-version-bump` | It checks only that `VERSION` *changed*, not that it increased or is unused. It runs only on PRs. | `0.2.0 → 0.1.9`, or reusing an old version, passes. Pushes straight to `main` (possible on Free private repositories) skip it. | Compare with `sort -V` against the base version, and also run it on `push`. |
| 13 | `agent-container-init.sh:97-102` | `export PROMPT_COMMAND='history -a'` overwrites any existing `PROMPT_COMMAND`. | Can break shell integrations that chain on `PROMPT_COMMAND`. | `PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}"`. |
| 14 | `ci.yml` vs. local `check-template` | `hadolint` runs only in CI, and CI installs `shellcheck` from the runner's apt rather than the image's. | A local `check-template` pass can still fail in CI, and the reverse. | Add `hadolint` to the image (pinned) and to `check-template`, or run CI's checks inside the image as `base-image.yml` already does. |
| 15 | `justfile:117` | `WORKER_AGENT={{worker}}` is interpolated without quoting. | An argument containing spaces or shell metacharacters is word-split or executed. Low risk, since a human types it. | `WORKER_AGENT={{quote(worker)}}`. |
| 16 | `GIT_CONFIG_*` env (`devcontainer.json:15-17`) | `core.hooksPath=.githooks` applies to *every* repository used in the container. | Any other repository cloned inside the container (a dependency, a scratch clone) has its own hooks silently disabled. | Document it, or scope it with `includeIf` in a container-only global gitconfig. |

### Smaller notes

* `CLAUDE_CONFIG_DIR` is set both in the Dockerfile and in `containerEnv`. This is harmless, but it is two places to keep in sync.
* `ci.yml` jobs have no `timeout-minutes`, and `base-image.yml` builds a full image weekly in **every** derived project (see Concept §4).
* Task `001`'s `verify:` runs `taskmd validate` and then `just check`, which runs it again. It also uses `type: assert`. Confirm that `taskmd verify` supports that type. **(verify)**
* `herdr-start.sh` only fetches the Reviewer clone when it starts. That works, because `review-task` fetches and checks out the handed-off SHA each round, but the header comment implies the clone is kept up to date.

---

## 4. Suggested priorities

1. **Fix the UID problem (#1)** before anyone uses the template on native Linux or WSL. It is cheap and blocks use outright.
2. **Decide the task-state model** (#2 and #7, Concept §2) in an ADR. It affects every skill.
3. **Make seeded agent configs converge** (#3) and **verify the volume and binary layout** (#4). Otherwise security fixes never reach existing projects.
4. **Add network egress control**, or record explicitly in an ADR that it is out of scope.
5. **Turn the handoff protocol into `just` recipes** and add `bats` tests for the hook, the version-bump check and `herdr-start`.
6. **Separate template infrastructure from the project scaffold** (publish the image to GHCR) and fix the documentation drift in the explainer and `AGENTS.md`.

Overall, this is a thoughtful, unusually well-documented template whose security reasoning is more honest than most. Its main weaknesses are not careless code. They are places where a distributed system (several agents, branches, volumes and image versions) is coordinated only by convention, and where the state that needs a single owner (task status, agent configuration, the base image) is copied instead.
