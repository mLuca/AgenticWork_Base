---
id: "tpl-054"
title: "Human gate: build, tag, and adopt base image 0.2.7"
status: completed
priority: low
dependencies: ["tpl-053"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "base-image/v0.2.7 on origin and the revision label of agentic-work-base:0.2.7 name the same commit; in the rebuilt devcontainer, NoNewPrivs is 1, the git identity is still set, and just herdr-start brings up a Worker and a Codex Reviewer without an update dialog"
completed_at: 2026-12-29
---

# Human Gate: Adopt Base Image `0.2.7`

## Reference

* `tasks/template-repo-task/tpl-053-base-image-0-2-7-small-hardening.md`
* `tasks/template-repo-task/tpl-034-human-adopt-base-image-0-2-6.md` (the same steps for 0.2.6)

## Context & Scope

On the host, after `tpl-053` is merged and with no task in flight:
1. Run `scripts/template/release-base-image.sh` and rebuild the devcontainer.
2. In the container: `grep NoNewPrivs /proc/self/status` shows 1, and `git config user.name` still shows the name.
3. `just herdr-start claude codex`: the Codex pane reaches its prompt without an update dialog. Let the pair take one small task, which shows that the CLIs work with `no-new-privileges`.

## Acceptance Criteria

* [x] The `verify` block holds.
* [x] The result is in this task's worklog; anything that went wrong is a `FOLLOW-UP:`.
