---
id: "tpl-014"
title: "Human gate: build, tag, and adopt base image 0.2.3 after tpl-013 merges"
status: pending
priority: medium
dependencies: ["tpl-013"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "agentic-work-base:0.2.3 exists locally with org.opencontainers.image.revision equal to the tpl-013 merge commit, git tag base-image/v0.2.3 points at that commit on origin, and the devcontainer has been rebuilt on 0.2.3 and starts its Herdr panes"
---

# Human Gate: Build, Tag, and Adopt Base Image `0.2.3`

## Reference

* `tasks/template-repo-task/tpl-013-ubuntu-digest-bump-0-2-3.md`
* `tasks/template-repo-task/tpl-012-human-rebuild-base-image-0-2-2.md` (the same procedure for `0.2.2`)
* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `base-image/vX.Y.Z` tags, OCI labels)

## Context & Scope

`tpl-013` pins a new Ubuntu digest and bumps the version to `0.2.3`. Agents have no Docker access, so the image must be built on the host. The new base only reaches your containers once it is built and the devcontainer is rebuilt.

**Owner: the human, on the host.** No Worker or Reviewer picks up this task. Do it after `tpl-012` is finished, so `0.2.2` is validated before `0.2.3` replaces it.

In scope (on the host, after `git pull --ff-only` on `main`):
1. Build the image: `.\scripts\build-base-image.ps1` (or `./scripts/build-base-image.sh`).
2. Tag the release: `git tag base-image/v0.2.3 <tpl-013 merge commit>` and push the tag from the host.
3. Rebuild the devcontainer (**Dev Containers: Rebuild Container**) and confirm the Herdr panes start.
4. Set this task to `completed` through the next `plan/<slug>` PR (ADR-0006: no direct commits to `main`).

Out of scope:
* Any code change. If the build fails, open a follow-up task instead of fixing it here.

## Acceptance Criteria

- [ ] `docker image inspect agentic-work-base:0.2.3` shows `org.opencontainers.image.revision` equal to the `tpl-013` merge commit.
- [ ] Git tag `base-image/v0.2.3` exists on `origin`.
- [ ] The devcontainer rebuilt on `0.2.3` starts and the Herdr panes run.

## Verification

```powershell
docker image inspect agentic-work-base:0.2.3 --format '{{json .Config.Labels}}'
git ls-remote --tags origin base-image/v0.2.3
```
