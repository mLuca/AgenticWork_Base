---
id: "tpl-027"
title: "Human gate: build, tag, and adopt base image 0.2.5 after tpl-026 merges"
status: completed
priority: low
dependencies: ["tpl-026"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "git tag base-image/v0.2.5 points at the tpl-026 merge commit on origin; agentic-work-base:0.2.5 exists locally with org.opencontainers.image.revision equal to that commit; after a devcontainer rebuild, agy's settings.json deny list contains the .env rules and the Herdr panes start"
completed_at: 2026-12-27
---

# Human Gate: Build, Tag, and Adopt Base Image `0.2.5`

## Reference

* `tasks/template-repo-task/tpl-026-agy-env-deny-rules-0-2-5.md`
* `tasks/template-repo-task/tpl-014-human-rebuild-base-image-0-2-4.md` (the same procedure for `0.2.4`)
* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `base-image/vX.Y.Z` tags, OCI labels)

## Context & Scope

Steps, on the host after `tpl-026` merges and `git pull --ff-only`:
1. Build `agentic-work-base:0.2.5` with `scripts/build-base-image.ps1` (or `.sh`) from the merge commit.
2. Tag `base-image/v0.2.5` at the `tpl-026` merge commit and push the tag.
3. Rebuild the devcontainer; confirm the `agy` deny list in `~/.gemini/antigravity-cli/settings.json` and that `just herdr-start` works.

## Acceptance Criteria

* [ ] The `verify` assertion holds.

## Verification

* `docker image inspect agentic-work-base:0.2.5`, `git ls-remote --tags origin base-image/v0.2.5`, and the `agy` settings file in the rebuilt container.
