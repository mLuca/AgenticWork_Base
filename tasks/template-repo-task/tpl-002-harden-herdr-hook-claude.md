---
id: "tpl-002"
title: "Harden herdr-start.sh, pre-push hook, and .claude/settings.json"
status: completed
priority: high
dependencies: []
touches:
  - "scripts/herdr-start.sh"
  - ".githooks/pre-push"
  - ".claude/settings.json"
tags: ["template-maintenance", "scripts", "hardening", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-02
---

# Harden `herdr-start.sh`, `.githooks/pre-push`, and `.claude/settings.json`

## Reference

* `docs/reviews/2026-12-02-template-review.md` (Bugs #5, #8, #11; Smaller note on `herdr-start.sh` header)

## Context & Scope

In scope:
* Make `scripts/herdr-start.sh` idempotent: check `herdr workspace list` for an existing workspace labeled `${PROJECT_NAME}` and refuse (with a clear message to attach via `herdr` or close it first) rather than spawning a duplicate set of agents.
* Switch `jq -r` to `jq -er` in `scripts/herdr-start.sh` so changed/unexpected Herdr JSON output fails immediately instead of propagating literal `null`.
* Create the Reviewer clone in `scripts/herdr-start.sh` with `git clone --no-local` (added by the human during execution): a plain local clone hardlinks/reads the bind-mounted object store directly and fails with "dubious ownership" on Docker Desktop bind mounts; `--no-local` goes through the regular Git transport instead.
* Clarify the `scripts/herdr-start.sh` header comment that the Reviewer clone fetches on startup and `review-task` refreshes it on each review round.
* Fix `.githooks/pre-push` to check `git cat-file -e "${remote_sha}"` before `git merge-base --is-ancestor`, printing a clear "fetch first" message when the remote tip is not present locally instead of falsely blaming a force push.
* Fix `.claude/settings.json`: change overly broad `Bash(rm -rf /*)` (which blocks legitimate cleanup under `/tmp/...` or `/workspaces/.../dist`) to exact `Bash(rm -rf /)`.

Out of scope:
* Writing `bats` tests for these scripts (`tpl-005`) or adding multi-pair launcher support (Phase 2).

## Acceptance Criteria

- [ ] Running `scripts/herdr-start.sh` twice for the same project refuses on the second run instead of spawning duplicate agents.
- [ ] All `jq` pane-ID extractions in `scripts/herdr-start.sh` use `jq -er` and fail cleanly on missing/null fields.
- [ ] `scripts/herdr-start.sh` creates the Reviewer clone with `git clone --no-local` (no "dubious ownership" failure on Docker Desktop bind mounts).
- [ ] `.githooks/pre-push` distinguishes an unfetched `$remote_sha` ("fetch first") from a true non-fast-forward force push.
- [ ] `.claude/settings.json` denies `Bash(rm -rf /)` instead of `Bash(rm -rf /*)`.
- [ ] `shellcheck` and `just check-template` pass cleanly.

## Verification

```bash
just check-template
```
