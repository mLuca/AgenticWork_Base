---
id: "tpl-016"
title: "Add the shared GitHub helper library for agent recipes (token from .env, rule check, credential-helper push, Tier 0 fallback)"
status: completed
priority: high
dependencies: []
touches:
  - "scripts/agent-github.sh"
  - "tests/agent-github.bats"
  - "tests/stub-gh.bash"
  - ".claude/settings.json"
tags: ["template-maintenance", "agent-prs", "github", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-github.bats"
completed_at: 2026-12-24
---

# Shared GitHub Helper Library for Agent Recipes

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.1 (credential and delivery, D5), §4.2 (what `publish` verifies), §4.3 (exit codes), §4.6 (Tier 0 fallback), §8 (token delivery tests)
* `docs/adr/0012-agent-published-draft-prs.md` Decisions 1 and 2
* `docs/adr/0011-persistent-git-identity-volume.md` (why `runArgs --env-file` stays commented out)

## Context & Scope

Every later recipe of spec 0001 (`sync-main`, `pick`, `publish`, `pr-status`, `reopen`, `close-superseded`, `cleanup-merged`) needs the same building blocks. This task adds them once, as a library that other scripts `source`, plus the `gh` test stub the later tasks reuse. It adds no `just` recipe.

In scope:
* `scripts/agent-github.sh`, a sourced bash library (`set -euo pipefail` safe, shellcheck clean) with:
  * **Exit codes** as named constants: 0 success, 1 error, 2 idle, 3 needs host.
  * **Main worktree root:** from `git rev-parse --git-common-dir`, made absolute with `cd ... && pwd` (it returns a relative `.git` inside the main checkout), so it works from any linked worktree.
  * **Token loading** from `<main root>/.env`, never `source`d: the last uncommented `GH_TOKEN=` line, value after the first `=` (`cut -d= -f2-`), trailing `\r` stripped, optional surrounding single or double quotes stripped. If `.env` has no token, fall back to an existing `GH_TOKEN` in the environment. The token is held in a non-exported variable and passed only to the processes the library starts (`GH_TOKEN=... gh ...`).
  * **`gh` wrapper** that injects the token for one call, and maps a 401 to "token invalid or expired, see `.env.example`" plus the Tier 0 fallback.
  * **Origin check:** `origin` must be an `https://github.com/<owner>/<repo>(.git)` URL; an SSH URL fails with a hint to switch it.
  * **Rule verification** (§4.2): `gh api repos/{owner}/{repo}/rules/branches/main` must report active `pull_request`, `non_fast_forward` and `deletion` rules, and a `required_status_checks` rule containing `Completed tasks carry the approved tag`. API failure counts as "not verified" (fail closed). A helper also returns the required check names, for `pr-status`.
  * **Push helper:** `git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push ...` with the token in that process's environment only. It refuses `--force`/`-f`, refuses `main`/`master` as the target, and detects GitHub's rejection of workflow-file changes ("refusing to allow ... workflow") so callers can print "needs host push (workflow files changed)" and exit 3.
  * **Tier 0 printer:** a helper that prints the exact host commands for a given action and exits 3.
* `tests/stub-gh.bash`: a `gh` stub for bats that records every call (arguments and whether `GH_TOKEN` was set) to a log file and answers from canned responses in a per-test directory, so later test files add responses without editing this file.
* `tests/agent-github.bats`: token parsing (CRLF, quotes, comments, `=` in the value, a `.env` containing `$(...)` runs nothing, env fallback), main root from a linked worktree, the token reaching the stub but not the caller's environment, origin check, each missing rule failing closed, API failure failing closed, push refusals, the workflow-rejection detection, 401 mapping.
* `.claude/settings.json`: add `Read(./.env)`, `Read(./.env.*)` and `Bash(cat .env*)` to the deny list (soft guard, §4.1). Keep `.env.example` readable.

Out of scope:
* The `agy` deny rule (baked into the base image): `tpl-026`.
* Any `just` recipe or caller script: later tasks.
* Docs (`.env.example`, `AGENTS.md`): `tpl-024`.

## Acceptance Criteria

* [ ] `scripts/agent-github.sh` provides the helpers above, sources cleanly under `set -euo pipefail`, and passes `just lint-shell`.
* [ ] The token is read without executing `.env`, handles CRLF, quotes, comments and `=` in the value, and never appears in the caller's environment or in any output.
* [ ] Rule verification fails closed on every missing rule, on a missing approval check, and on API errors.
* [ ] The push helper never force-pushes, never pushes `main`/`master`, and reports workflow-file rejections distinctly.
* [ ] `tests/stub-gh.bash` is reusable by other test files without editing it.
* [ ] `.claude/settings.json` denies reading `.env` and `.env.*` and still validates.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-github.bats`
* `just check-template`
