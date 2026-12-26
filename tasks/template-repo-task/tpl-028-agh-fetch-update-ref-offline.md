---
id: "tpl-028"
title: "Move the authenticated fetch into agh_fetch, update main locally in sync-main, and add start-task --offline"
status: completed
priority: high
dependencies: ["tpl-017"]
touches:
  - "scripts/agent-github.sh"
  - "tests/agent-github.bats"
  - "scripts/agent-flow.sh"
  - "tests/agent-flow.bats"
  - "justfile"
tags: ["template-maintenance", "agent-prs", "github", "worktrees", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-github.bats tests/agent-flow.bats"
completed_at: 2026-12-26
---

# `agh_fetch`, Local `main` Update, and `start-task --offline`

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.3 (`sync-main` fetching and ref update, offline option, `start-task`), §4.6, §5, §8 (amended 2026-12-24)
* `docs/adr/0012-agent-published-draft-prs.md` Decisions 2 and 7
* `tasks/template-repo-task/.worklogs/tpl-017.md` (the three promoted follow-ups and the Reviewer's notes)

## Context & Scope

`tpl-017` added `sync-main` and `start-task` with its own fetch helper (`run_fetch`/`fetch_origin` in `scripts/agent-flow.sh`). That helper reads the token itself and repeats the auth-error patterns, which belongs in the library next to `agh_push`. Its tokenless attempt also doesn't clear `credential.helper`, so a helper configured elsewhere (VS Code's in `/etc/gitconfig`) could answer for a private origin. On a private repository without a token, `start-task` can never get past `sync-main`.

In scope:
* **`agh_fetch <fetch arguments>`** in `scripts/agent-github.sh`, replacing `run_fetch`/`fetch_origin`:
  * the tokenless attempt runs with `-c credential.helper=`, `GIT_TERMINAL_PROMPT=0` and an empty `GIT_ASKPASS`;
  * only when origin asks for a credential: load the token (exit 3 with the host commands if none), check the HTTPS `origin` (`agh_origin_repo`), and retry with the per-command helper as `agh_push` does. Local-path remotes in test fixtures keep working because the HTTPS check happens only on that retry;
  * git's output goes through `_agh_show_masked`, and `_agh_show_masked` only substitutes when `_AGH_TOKEN` is non-empty;
  * 401-style failures on the retry map to "token invalid or expired, see `.env.example`" and exit 3.
  * No script outside the library reads `_AGH_TOKEN` afterwards.
* **`sync-main`**, when `main` is checked out nowhere: read `target="$(git rev-parse refs/remotes/origin/main)"` once, then `git update-ref -m "sync-main: fast-forward to origin/main" refs/heads/main "${target}" "${old}"`, with `old` the current value, or empty when `refs/heads/main` doesn't exist. No second fetch. The existing divergence check stays before it.
* **`start-task --offline`**: skips `sync-main`, prints a warning that keeping `main` fresh is the human's job, still `cd`s to `agh_main_root` and refuses without `refs/heads/main`, so the worktree is never created under the caller's directory.
* **`justfile`**: `start-task` takes the flag first, `just start-task --offline <id> [<base>]`, without forcing an empty `base` placeholder. Use `[positional-arguments]` with `*args`, or an equivalent that the pinned `just` supports, and keep `just start-task <id>` and `just start-task <id> <base>` working.

Out of scope:
* `pick --offline`: `tpl-018`, which depends on this task.
* Documentation: `tpl-024`.

## Acceptance Criteria

* [ ] `agh_fetch` clears `credential.helper` on the tokenless attempt (a stub helper is never called), checks HTTPS only on the token retry, masks the token in git's output, and exits 3 without a token or with a rejected one.
* [ ] `scripts/agent-flow.sh` has no fetch or token code of its own.
* [ ] `sync-main` with `main` checked out nowhere fetches once and updates the ref atomically with a reflog message, including when `refs/heads/main` doesn't exist yet.
* [ ] `just start-task --offline <id> [<base>]` creates the worktree without fetching, warns, works when called from another directory or a linked worktree, and refuses without `refs/heads/main`. The existing forms still work.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-github.bats tests/agent-flow.bats` (stub credential helper never called; local-path fixture remote; masked output with and without a token; single fetch plus reflog message; missing `refs/heads/main`; `--offline` from another directory, from a linked worktree, and without `refs/heads/main`; the three `just start-task` call forms)
* `just check-template`
