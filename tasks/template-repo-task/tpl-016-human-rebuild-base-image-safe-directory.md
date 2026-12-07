---
id: "tpl-016"
title: "Human gate: build, tag, and adopt the base image from tpl-015; verify safe.directory live"
status: pending
priority: high
dependencies: ["tpl-015"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "agentic-work-base:<tpl-015 version> exists locally with org.opencontainers.image.revision equal to the tpl-015 merge commit, git tag base-image/v<tpl-015 version> is on origin, and after a devcontainer rebuild on a Windows host `git status` and `git worktree list` work in a fresh terminal without any manual safe.directory step"
---

# Human Gate: Build, Tag, and Adopt the `tpl-015` Base Image; Verify Live

## Reference

* `tasks/template-repo-task/tpl-015-safe-directory-system-config.md`
* `tasks/template-repo-task/tpl-014-human-rebuild-base-image-0-2-3.md` (same procedure)
* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `base-image/vX.Y.Z` tags, OCI labels)

## Context & Scope

`tpl-015` fixes the "dubious ownership" failure that VS Code's `~/.gitconfig` overwrite causes on Windows hosts. Agents cannot build the image or rebuild their own container, and the fix can only be confirmed on the affected host.

**Owner: the human, on the host.** No Worker or Reviewer picks up this task.

In scope (on the host, after `git pull --ff-only` on `main`):
1. Build the image: `.\scripts\build-base-image.ps1` (or `./scripts/build-base-image.sh`).
2. Tag the release: `git tag base-image/v<version> <tpl-015 merge commit>` and push the tag from the host.
3. **Dev Containers: Rebuild Container**, then in a new terminal run `git status` and `git worktree list`. Both must work without adding `safe.directory` by hand.
4. Set this task to `completed` through the next `plan/<slug>` PR (ADR-0006).

Out of scope:
* Any code change. If the check fails, open a follow-up task.

## Acceptance Criteria

- [ ] `org.opencontainers.image.revision` of the new image equals the `tpl-015` merge commit.
- [ ] Git tag `base-image/v<version>` exists on `origin`.
- [ ] After a rebuild, `git status` and `git worktree list` work in a fresh terminal with no manual `safe.directory`.

## Verification

```powershell
docker image inspect agentic-work-base:<version> --format '{{json .Config.Labels}}'
git ls-remote --tags origin base-image/v<version>
```
