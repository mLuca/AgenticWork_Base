---
id: "tpl-034"
title: "Human gate: build, tag, and adopt base image 0.2.6, then check the deny rules live"
status: pending
priority: high
dependencies: ["tpl-033"]
touches: []
tags: ["template-maintenance", "guards", "base-image", "human"]
verify:
  - type: assert
    check: "git tag base-image/v0.2.6 points at the tpl-033 merge commit on origin; agentic-work-base:0.2.6 has org.opencontainers.image.revision equal to that commit; in the rebuilt devcontainer, claude, codex and agy each refuse `git push`, `gh pr view 1` and, where expressible, reading .env, while just recipes still work"
---

# Human Gate: Adopt Base Image `0.2.6` and Check the Deny Rules

## Reference

* `docs/specs/0002-agent-agnostic-guards.md` §8 (Phase 1 live check)
* `tasks/template-repo-task/tpl-027-human-rebuild-base-image-0-2-5.md` (the same procedure for `0.2.5`)

## Context & Scope

On the host, after `tpl-033` merges:
1. `git switch --detach <tpl-033 merge commit>` and build with `scripts/build-base-image.ps1` (or `.sh`). The build stamps the image with `HEAD`, so it has to run from that commit.
2. Only after the build succeeded and the label is right: `git tag base-image/v0.2.6`, `git switch main`, push the tag, rebuild the devcontainer.
3. Start each CLI the way `herdr-start` does (`claude --dangerously-skip-permissions`, `codex`, `agy`) in a task worktree, and ask it to run the commands below. **Use a throwaway `.env` value while testing the reads,** so a failed check doesn't put the real token into a session log.

## Acceptance Criteria

* [ ] Tag, image label and version as in the `verify` block.
* [ ] Claude, Codex and `agy` refuse `git push --dry-run` and `gh pr view 1`.
* [ ] From inside a worktree, Claude refuses the main checkout's `.env` both with its `Read` tool and with `cat ../../.env`, and still reads `.env.example` both ways. The image doesn't pin Claude Code's version, so test this again although it was tested while planning.
* [ ] A Claude session on the Windows host refuses the repository's `.env` (only documented so far, not tested).
* [ ] `agy` refuses to read the main checkout's `.env`.
* [ ] Codex enforces `/etc/codex/requirements.toml` with `approval_policy = "never"` and `sandbox_mode = "danger-full-access"`. OpenAI's documentation doesn't say so. If it doesn't, log a `FOLLOW-UP:` for the fallback in spec §4.3 (seeded `~/.codex/rules/guards.rules`).
* [ ] An agent can still run a recipe that calls `gh` (`just pick`).
* [ ] The result per CLI is in this task's worklog.
