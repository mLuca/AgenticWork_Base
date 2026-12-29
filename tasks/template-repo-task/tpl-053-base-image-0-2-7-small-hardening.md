---
id: "tpl-053"
title: "Base image 0.2.7: git identity mount point, no Codex update dialog, no-new-privileges"
status: completed
priority: low
dependencies: []
touches:
  - "base-image/"
  - ".devcontainer/"
  - "tests/container-init.bats"
  - "tests/git-identity.bats"
  - "docs/adr/0003-strict-isolation-and-hardening.md"
  - "docs/adr/0011-persistent-git-identity-volume.md"
  - ".env.example"
  - "scripts/setup-github.sh"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "base-image", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-29
---

# Base Image `0.2.7`: Small Hardening

## Reference

* `docs/adr/0011-persistent-git-identity-volume.md`, `docs/adr/0003-strict-isolation-and-hardening.md`

## Context & Scope

Nothing here is urgent. If another change needs a new image first, do this in the same version and adjust the number.

In scope:
1. **Mount point of the git identity volume.** `mkdir -p /home/dev/.config/git` moves from `.devcontainer/Dockerfile` to the other mount points in `base-image/Dockerfile`. Today, a derived project that puts `USER root` above that line gets a volume that belongs to root.
2. **No update dialog in Codex.** Codex is pinned in the image, but asks at every start whether to update. Herdr shows the pane as `blocked`, and a handoff to it fails until someone answers. `agent-container-init.sh` adds `check_for_update_on_startup = false` to the managed Codex keys, only if the user hasn't set it. Tested with Codex 0.172.0: with this setting, the dialog doesn't appear.
3. **`no-new-privileges`.** `.devcontainer/devcontainer.json` gets `"runArgs": ["--security-opt=no-new-privileges:true"]`, so setuid programs can't raise privileges. The container has no `sudo` that could need them. Tested with image 0.2.6: `git`, `just`, `herdr`, `node` and the three CLIs start. The commented `--env-file` line with its warning (ADR-0012) stays, worded so that nobody ends up with two `runArgs`.
4. `base-image/VERSION`, `BASE_IMAGE_TAG` and the mentions of the version, as the gate requires.

Out of scope:
* **`worktree.useRelativePaths`.** It would let the host's Git see the container's worktrees, but the first such worktree raises `core.repositoryformatversion` to 1 and sets `extensions.relativeWorktrees` in the shared `.git/config`, and both stay after the worktree is removed (tested). From then on, Git before 2.48 refuses the whole repository on the host, for example the one in Ubuntu 24.04. That is too high a price for every derived project.
* Building, tagging and adopting the image: `tpl-054`.

## Acceptance Criteria

* [ ] In the built image, `/home/dev/.config/git` exists and belongs to `dev`; `.devcontainer/Dockerfile` no longer creates it.
* [ ] `agent-container-init` adds the Codex key to a new and to an existing config, and keeps a value the user has set.
* [ ] `devcontainer.json` has exactly one active `runArgs`, without `--env-file`.
* [ ] `just check-template` passes, and so does the image build in CI.

## Verification

* `bats tests/container-init.bats`
* `just check-template`
