---
id: "tpl-007"
title: "Human gate: build, tag, and adopt base image 0.2.1 after tpl-001 merges"
status: completed
priority: high
dependencies: ["tpl-001"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "agentic-work-base:0.2.1 exists locally with the expected OCI labels, git tag base-image/v0.2.1 points at the tpl-001 merge commit, and the devcontainer has been rebuilt on 0.2.1 (id -u prints 1000; hadolint and bats are on PATH)"
---

# Human Gate: Build, Tag, and Adopt Base Image `0.2.1`

## Reference

* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `base-image/vX.Y.Z` tags, OCI labels)
* `tasks/template-repo-task/tpl-001-base-image-uid-convergence-oci.md`

## Context & Scope

Agents run inside the devcontainer, which has no Docker access, so they cannot build the base image or switch their own container to it. Once `tpl-001` merges, `.devcontainer/Dockerfile` pins `0.2.1`, and the next container rebuild fails until that image exists locally. `tpl-003` needs `hadolint` and `tpl-005` needs `bats`, neither of which is in the `0.2.0` image, so both wait for this step.

**Owner: the human, on the host.** No Worker or Reviewer picks up this task.

In scope (on the host, after `git pull --ff-only` on `main`):
1. Build the image: `.\scripts\build-base-image.ps1` (or `./scripts/build-base-image.sh`).
2. Tag the release: `git tag base-image/v0.2.1 <tpl-001 merge commit>` and push the tag from the host.
3. Rebuild the devcontainer (**Dev Containers: Rebuild Container**) and confirm the Herdr panes start.
4. Set this task to `completed` through the next `plan/<slug>` PR (ADR-0006: no direct commits to `main`).

Out of scope:
* Any code change. If the build fails, open a follow-up task instead of fixing it here.

## Acceptance Criteria

- [x] `docker image inspect agentic-work-base:0.2.1` shows `org.opencontainers.image.revision` equal to the `tpl-001` merge commit.
- [x] Git tag `base-image/v0.2.1` exists on `origin`.
- [x] Inside the rebuilt container: `id -u` prints `1000`, and `hadolint --version` and `bats --version` succeed.

## Verification

```powershell
docker image inspect agentic-work-base:0.2.1 --format '{{json .Config.Labels}}'
git ls-remote --tags origin base-image/v0.2.1
```
