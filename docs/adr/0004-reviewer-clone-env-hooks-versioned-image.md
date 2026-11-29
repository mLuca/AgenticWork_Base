# ADR-0004: Reviewer Clone, Env-Scoped Git Hooks, Versioned Base Image, and CI Hardening

* **Status:** Accepted (the "hard boundary" wording is clarified by ADR-0005)
* **Date:** 2026-11-29
* **Supersedes (in part):** ADR-0003 §2 (hook wiring via `core.hooksPath`), §3 (date-tagged image, duplicated CI pins), and §4 (Reviewer git worktree)

---

## Context

A second independent review of the ADR-0003 implementation, including a live build and run of the base image, found:
1. **Task state was split across checkouts.** The Reviewer's `.worktrees/reviewer` is a separate checkout, so `taskmd set --add-tag approved` and `taskmd worklog` run there changed only the Reviewer's copy. They never reached the task branch, and the 3-round circuit breaker had no reliable round count. The Worker also committed *before* setting `in-review` and logging the handoff, so that metadata was invisible to any other checkout. Separately, `taskmd` stores worklogs in an untracked `tasks/.worklogs/` directory, not in the task body.
2. **`git worktree add` inside the bind-mounted repo writes container-absolute paths into the host-visible `.git`.** The base image ships git 2.43, which predates relative worktree paths. It also nests a second copy of the repo inside the workspace.
3. **`git config core.hooksPath` in `agent-container-init.sh` wrote into the bind-mounted `.git/config`**, so the hook also fired on host pushes. That is why an `ALLOW_PROTECTED_PUSH` override existed, and the override was bypassable by anything that could set an environment variable.
4. **The base image was tagged with the build date.** A fresh clone failed to build on any other day until `.devcontainer/Dockerfile` was edited, and a rebuilt tag silently replaced an older one. Tool pins and script lists were also duplicated between `ci.yml`, `justfile`, and the Dockerfile, CI actions were pinned by tag, and nothing built the image after the initial commit.

## Decision

1. **One owner for task state, one place for code under review.**
   * Task state (status, tags, `tasks/.worklogs/`) lives in the **Worker's working tree**. The Reviewer reads and writes it with `taskmd -d <worker-tree>/tasks ...`, never with plain `taskmd` inside its own checkout.
   * The Worker sets `in-review` and logs the handoff **before** committing, and commits `tasks/` (including `.worklogs/`) again as soon as a verdict arrives.
   * The Reviewer reviews the committed SHA from a **container-local clone** (`/tmp/herdr-review/<project>`, created by `scripts/herdr-start.sh`) instead of a worktree. The clone writes nothing into the host-visible `.git`, sits outside the repo, and only sees committed state.
   * Handoff messages carry `commit=` and `worktree=<abs path>` so parallel Workers (`.worktrees/task-<id>`) are addressed correctly. Parallel Worker worktrees must be created and pruned from inside the container.
   * Handoffs use `herdr agent wait` + `herdr agent prompt` (bracketed-paste safe, rejects `agent_blocked`) instead of `pane send-text` + `send-keys`.
2. **Hooks are activated per container by environment, not by repo config.** `.devcontainer/devcontainer.json` sets `GIT_CONFIG_COUNT/KEY_0/VALUE_0` (`core.hooksPath=.githooks`) in `containerEnv`. The host's `.git/config` is untouched, host pushes are unaffected, and the `ALLOW_PROTECTED_PUSH` override is removed. The hook is explicitly a **soft** guard (`--no-verify` or unsetting the variables bypasses it); GitHub rulesets plus a repo-scoped PAT remain the hard boundary.
3. **`agy` deny rules** use `command(<token prefix>)` entries mirroring `.claude/settings.json` (now including `git push origin main|master`). Antigravity matches these by literal token prefix, so they are best-effort only.
4. **Semantic base-image versioning.** `base-image/VERSION` is the single version source. `scripts/build-base-image.{sh,ps1}` tag `agentic-work-base:<VERSION>` and `:latest`, and refuse to overwrite an existing version tag without `--force` / `-Force`. `.devcontainer/Dockerfile` pins `ARG BASE_IMAGE_TAG=<VERSION>`, and `just check-template` fails if the two drift apart.
5. **CI with one source of truth.**
   * `ci.yml` reads tool versions and SHA256 sums from the `ARG` lines in `base-image/Dockerfile`, installs `just` and `taskmd`, and runs `just check-template` instead of duplicating script lists and JSON checks.
   * Third-party actions are pinned to full commit SHAs, and workflows run with `permissions: contents: read`.
   * `base-image.yml` builds the image weekly, on dispatch, and on PRs touching `base-image/**`, then verifies the toolchain and runs `just check-template` inside it, so drift in the unpinned vendor installers (`herdr`, `agy`, `claude`) is caught early.
   * `base-image/Dockerfile` carries two scoped hadolint directives (`ignore=DL3064` for the `USERNAME` build arg, which is not a secret, and `shell=/bin/bash` for the bash-array `RUN`).

## Alternatives Considered

1. **Keep the Reviewer worktree and tell the Reviewer to use `taskmd -d`:** Rejected because the host-visible `.git/worktrees/` pollution and the nested working copy remain.
2. **Single-writer model (Reviewer only messages the Worker, who records every verdict):** Rejected because a stopped or blocked Worker would leave `approved` or `blocked` unrecorded.
3. **Publishing the image to GHCR and pinning by digest:** Deferred. It would remove local builds entirely, but needs registry auth and package visibility decisions per project.
4. **`versions.env` shared by Dockerfile and CI:** Rejected because `ARG` defaults cannot read it without extra `--build-arg` wiring in every build entry point.

## Consequences

* **Positive:** The approval loop records verdicts durably on the task branch; the 3-round breaker counts reliably; no host-visible git side effects; fresh clones build on any date; CI and the Dockerfile share one set of pins; vendor-installer drift is detected within a week.
* **Negative / Tradeoffs:** The Reviewer's clone does not contain the Worker's uncommitted changes, so Workers must commit before handoff. Rebuilding an unchanged version now needs `--force`. Reviewer clones need their own dependency installs, like any fresh checkout.
