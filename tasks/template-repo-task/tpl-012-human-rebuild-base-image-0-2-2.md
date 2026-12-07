---
id: "tpl-012"
title: "Human gate: build, tag, and adopt base image 0.2.2 after tpl-011 merges; verify the symlink warning live"
status: completed
priority: high
dependencies: ["tpl-011"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
completed_at: 2026-12-07
verify:
  - type: assert
    check: "agentic-work-base:0.2.2 exists locally with org.opencontainers.image.revision equal to the tpl-011 merge commit, git tag base-image/v0.2.2 points at that commit on origin, and on the Windows host without Developer Mode a devcontainer rebuild completes postCreateCommand (exit 0) with the symlink WARNING and remedy in its output, followed by the git-identity step"
---

# Human Gate: Build, Tag, and Adopt Base Image `0.2.2`; Verify the Symlink Warning Live

## Reference

* `tasks/template-repo-task/tpl-011-tolerate-workspace-symlink-failure.md`
* `tasks/template-repo-task/tpl-007-human-rebuild-base-image-0-2-1.md` (the same procedure for `0.2.1`)
* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `base-image/vX.Y.Z` tags, OCI labels)

## Context & Scope

`tpl-011` changes `base-image/agent-container-init.sh` and bumps `base-image/VERSION` and `BASE_IMAGE_TAG` (expected `0.2.2`; use whatever version `tpl-011` actually sets). Agents run inside the devcontainer and have no Docker access, so they cannot build that image, tag the release, or rebuild their own container. The fix can also only be checked end to end on the affected host: a Windows bind mount where symlinks are not allowed.

**Owner: the human, on the host.** No Worker or Reviewer picks up this task.

In scope (on the host, after `git pull --ff-only` on `main`):
1. Build the image: `.\scripts\build-base-image.ps1` (or `./scripts/build-base-image.sh`).
2. Tag the release: `git tag base-image/v0.2.2 <tpl-011 merge commit>`, and push the tag from the host.
3. With Windows Developer Mode **off**, rebuild the devcontainer (**Dev Containers: Rebuild Container**). Confirm that `postCreateCommand` succeeds, that the output shows the multi-line symlink WARNING with the remedy, and that the git identity step (`git-identity.sh`) runs after it.
4. Optional: enable Developer Mode, rebuild again, and confirm that `.claude/skills` is now a symlink to `../.agents/skills` and the warning is gone.
5. Set this task to `completed` through the next `plan/<slug>` PR (ADR-0006: no direct commits to `main`).

Out of scope:
* Any code change. If the build or the live check fails, open a follow-up task instead of fixing it here.

## Acceptance Criteria

- [x] `docker image inspect agentic-work-base:0.2.2` shows `org.opencontainers.image.revision` equal to the `tpl-011` merge commit.
- [x] Git tag `base-image/v0.2.2` exists on `origin`.
- [x] Without Developer Mode, a devcontainer rebuild on 0.2.2 completes `postCreateCommand`, prints the symlink warning and remedy, and runs the git identity step.

## Verification

```powershell
docker image inspect agentic-work-base:0.2.2 --format '{{json .Config.Labels}}'
git ls-remote --tags origin base-image/v0.2.2
```
