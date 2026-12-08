---
id: "tpl-014"
title: "Human gate: tag 0.2.3, then build, tag, and adopt base image 0.2.4 after tpl-013 and tpl-015 merge"
status: completed
priority: high
dependencies: ["tpl-013", "tpl-015"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "git tag base-image/v0.2.3 points at the tpl-013 merge commit and base-image/v0.2.4 at the tpl-015 merge commit, both on origin; agentic-work-base:0.2.4 exists locally with org.opencontainers.image.revision equal to the tpl-015 merge commit; after a devcontainer rebuild on the Windows host, `git status` and `git worktree list` work in a fresh terminal without any manual safe.directory step, and the Herdr panes start"
completed_at: 2026-12-08
---

# Human Gate: Tag `0.2.3`, Then Build, Tag, and Adopt Base Image `0.2.4`

## Reference

* `tasks/template-repo-task/tpl-013-ubuntu-digest-bump-0-2-3.md` (Ubuntu digest bump, `0.2.3`)
* `tasks/template-repo-task/tpl-015-safe-directory-system-config.md` (system `safe.directory`, `0.2.4`)
* `tasks/template-repo-task/tpl-012-human-rebuild-base-image-0-2-2.md` (the same procedure for `0.2.2`)
* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `base-image/vX.Y.Z` tags, OCI labels)

## Context & Scope

`tpl-013` pins a new Ubuntu digest as `0.2.3`. `tpl-015` fixes the "dubious ownership" failure on fresh Windows containers as `0.2.4`, on top of it. Building and adopting `0.2.3` on its own would mean a rebuild that still has the bug, followed straight away by another rebuild, so this gate waits for both and adopts only `0.2.4`. `0.2.3` is still tagged, so every version in `base-image/VERSION` history has its source marker.

Agents have no Docker access, so the image must be built on the host, and the fix can only be confirmed on the affected Windows host.

**Owner: the human, on the host.** No Worker or Reviewer picks up this task.

**Do not rebuild the devcontainer between the `tpl-013` and `tpl-015` merges.** Once `tpl-013` merges, `main` pins `BASE_IMAGE_TAG=0.2.3`, an image that is never built locally, so a rebuild would fail. Keep using the running `0.2.2` container until this gate.

In scope (on the host, after `git pull --ff-only` on `main`):
1. Tag `0.2.3` without building it: `git tag base-image/v0.2.3 <tpl-013 merge commit>`.
2. Build the image: `.\scripts\build-base-image.ps1` (or `./scripts/build-base-image.sh`), which produces `0.2.4` and `latest`.
3. Tag `0.2.4`: `git tag base-image/v0.2.4 <tpl-015 merge commit>`, then push both tags from the host.
4. **Dev Containers: Rebuild Container**. In a new terminal, run `git status` and `git worktree list`: both must work without adding `safe.directory` by hand. Also run `HOME=$(mktemp -d) git status`, which proves the fix works from `/etc/gitconfig` alone and not only because the ADR-0010 setting `dev.containers.copyGitConfig: false` stopped VS Code overwriting `~/.gitconfig`. Start the pair with `just herdr-start` and confirm the panes run.
5. Set this task to `completed` through the next `plan/<slug>` PR (ADR-0006: no direct commits to `main`).

Out of scope:
* Any code change. If the build or the live check fails, open a follow-up task instead of fixing it here.

## Acceptance Criteria

- [x] Git tags `base-image/v0.2.3` (at the `tpl-013` merge commit) and `base-image/v0.2.4` (at the `tpl-015` merge commit) exist on `origin`.
- [ ] `docker image inspect agentic-work-base:0.2.4` shows `org.opencontainers.image.revision` equal to the `tpl-015` merge commit. **Waived**, see the Completion Note.
- [x] After a rebuild on `0.2.4`, `git status`, `git worktree list` and `HOME=$(mktemp -d) git status` work in a fresh terminal with no manual `safe.directory`, and the Herdr panes start.

## Completion Note (2026-12-08)

* Tags: `base-image/v0.2.3` is at `d28791c` (the `tpl-013` merge) and `base-image/v0.2.4` is at `11c27e6` (the `tpl-015` merge), both on `origin`.
* The local image `agentic-work-base:0.2.4` carries `org.opencontainers.image.revision=15536c269fd3d843dd718b59f006b0ba1ad9f645`, not `11c27e6`. It was built from `main` after PR #28 merged, and the build script stamps the checkout's `HEAD`. Step 2 did not say to build from the `tpl-015` merge commit.
* `git diff 11c27e6 15536c2 -- base-image scripts/build-base-image.sh scripts/build-base-image.ps1` is empty: PR #28 changed only docs and task files. The image content is therefore exactly what `base-image/v0.2.4` describes.
* The human decided to keep the label as is rather than rebuild for a cosmetic difference. Anyone tracing this image should read revision `15536c2` as equivalent to `11c27e6` for the build inputs.
* The live checks in step 4 passed.

## Verification

```powershell
docker image inspect agentic-work-base:0.2.4 --format '{{json .Config.Labels}}'
git ls-remote --tags origin base-image/v0.2.3 base-image/v0.2.4
```
