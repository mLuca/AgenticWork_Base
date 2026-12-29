# ADR-0003: Hardened Per-Project Isolation, Supply-Chain Pinning, and Merge-Gate Enforcement

* **Status:** Accepted (partially superseded by ADR-0004: hook wiring, image tagging, CI pins, and the Reviewer checkout; by ADR-0005: the "hard remote boundary" wording; and by ADR-0006: completion on branch merge)
* **Date:** 2026-11-29
* **Supersedes (in part):** ADR-0001 (shared CLI auth volumes, runtime `sudo`, and unpinned base image downloads) and clarifies ADR-0002 (soft vs. hard guardrails)

---

## Context

An independent review of the initial `AgenticWork_Base` template surfaced several security, reproducibility, and workflow-integrity gaps:
1. Sharing `agenticwork-{agy,claude,codex}-state` Docker volumes across projects exposed OAuth tokens, session transcripts, and mutable hook/skill directories across project boundaries, contradicting strict cross-project isolation. Passwordless runtime `sudo` for `dev` was also unnecessary.
2. CLI-specific deny lists (`.claude/settings.json`, `AGENTS.md`) were not uniform across `agy`/`codex` and can be bypassed by alternate git invocations; real remote enforcement must live in GitHub branch protection + PAT scopes, complemented by a cross-CLI local Git hook.
3. Allowing the Reviewer to mark tasks `completed` before human merge contradicted the human merge gate and prematurely unblocked dependent tasks in `taskmd`.
4. Unpinned tool downloads (`releases/latest`, `SUPERPOWERS_REF=main`), false-green `just check` placeholders, missing CI, and sharing a single working tree between Worker and Reviewer introduced reliability and safety risks.

## Decision

1. **Strict per-project container isolation:**
   * Scope CLI auth/state volumes per DevContainer (`agenticwork-{agy,claude,codex}-state-${devcontainerId}`), so logins survive rebuilds of *that* project while preventing any cross-project leakage of tokens, transcripts, hooks, or skills.
   * Remove `sudo` and `/etc/sudoers.d/dev` from the runtime container image (all system packages are installed as `USER root` at `docker build` time).
   * Set `ENV AGENTIC_WORK_CONTAINER=1` in `base-image/Dockerfile` and require it at the top of `scripts/herdr-start.sh` so autonomous flags (`--dangerously-skip-permissions`) can never run accidentally on a host.

2. **Layered guardrails (explicit soft vs. hard boundaries):**
   * **Hard remote boundary:** GitHub branch rulesets on `main` + single-repo Fine-Grained PATs (or no `GH_TOKEN` in the container).
   * **Cross-CLI local guardrail:** Tracked `.githooks/pre-push` (wired via `git config core.hooksPath .githooks` in `agent-container-init.sh`, using `[ -e .git ]` to support worktrees) blocking direct pushes to `main`/`master` and force pushes for every CLI.
   * **Soft CLI-level defense-in-depth:** `AGENTS.md` rules, `.claude/settings.json` deny list, and matching `agy` `permissions.deny` rules in `settings.json`. (Codex relies on the Git hook + GitHub rulesets when `approval_policy = "never"`.)

3. **Reproducible base image & CI verification:**
   * Pin `just`, `driangle/taskmd` (with SHA256 verification and strict single-executable extraction), `@openai/codex`, and `obra/superpowers` (exact commit SHA; fail build if any curated skill is missing).
   * Tag builds with both a versioned tag (`agentic-work-base:YYYY.MM.DD`) and `:latest` so projects can pin `ARG BASE_IMAGE`.
   * Document honestly that `herdr`, `agy`, and `claude` currently install via official vendor bootstrap scripts (`agy` verifies its downloaded package checksum internally).
   * Add `.github/workflows/ci.yml` (`shellcheck`, `hadolint`, pinned `taskmd validate`, JSON validation, plus a `project-checks` slot enabled in Task `001`), make `just check` placeholders fail loudly (`exit 1`), and provide `just check-template` for validating `AgenticWork_Base` itself.

4. **Isolated Reviewer worktree & strict human merge gate:**
   * `scripts/herdr-start.sh` creates/reuses an isolated detached git worktree at `.worktrees/reviewer` for the Reviewer pane so Reviewer checkouts and `just check` runs never disturb the Worker's working tree.
   * On Reviewer approval, tasks remain `in-review` with tag `approved` (`taskmd set <id> --add-tag approved`); `completed` is set only after the human merges to `main`.

## Consequences

* **Positive:** True cross-project isolation for both code and CLI state; reproducible, rate-limit-free Docker builds; fail-loud verification gates backed by CI; conflict-free Worker/Reviewer checkouts; accurate task dependency gating on `main`.
* **Negative / Tradeoffs:** You authenticate `agy`/`claude`/`codex` once per *new* project (rather than once globally across all projects), and upgrading pinned tools requires bumping versions/checksums in `base-image/Dockerfile`.

## Update (2026-12-29, tpl-053): `no-new-privileges`

`.devcontainer/devcontainer.json` starts the container with `--security-opt=no-new-privileges:true`. Without `sudo` (Decision 1), setuid programs of the base system could still raise privileges, and nothing in the container needs them to. A derived project that does need one at run time has to remove the option.
