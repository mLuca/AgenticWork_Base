---
id: "tpl-015"
title: "Register agent workspaces as git safe.directory in the image's /etc/gitconfig, so VS Code cannot wipe it"
status: pending
priority: high
dependencies: ["tpl-014"]
touches:
  - "base-image/Dockerfile"
  - "base-image/agent-container-init.sh"
  - "base-image/VERSION"
  - ".devcontainer/Dockerfile"
  - ".github/workflows/base-image.yml"
  - "tests/container-init.bats"
  - "explainer/"
  - "docs/adr/0009-system-gitconfig-scoped-hooks.md"
tags: ["template-maintenance", "base-image", "devcontainer", "git"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "In a container built from the new image, `git config --system --get-all safe.directory` lists the workspace patterns, `git -C /workspaces/<project> status` and `git worktree list` succeed with an empty ~/.gitconfig, and the same holds after VS Code rewrites ~/.gitconfig on attach"
---

# Register Agent Workspaces as `safe.directory` in `/etc/gitconfig`

## Reference

* `base-image/agent-container-init.sh` ("Allow git operations cleanly inside mounted workspaces")
* `base-image/Dockerfile` step 10 (`/etc/gitconfig` `includeIf` rules for `.githooks`, ADR-0009)
* `docs/adr/0009-*.md` (system config is root-owned, so agents cannot edit it, and Dev Containers never overwrite it)
* `tasks/template-repo-task/tpl-011-tolerate-workspace-symlink-failure.md` (the same Windows bind-mount ownership cause)

## Context & Scope

On a Windows host the workspace is a Docker Desktop bind mount that reports every file as owned by `root` (uid 0), while the container user is `dev` (uid 1000). Git therefore refuses the repository with `fatal: detected dubious ownership` unless `safe.directory` allows it.

`agent-container-init` adds the entry to the **global** config (`~/.gitconfig`) during `postCreateCommand`. Observed on 2026-12-07 in a fresh container: VS Code Dev Containers copies the host `~/.gitconfig` into the container about a second **after** post-create and overwrites the file, so the entry is lost. `git fetch`, `git status` and `git worktree list` then fail, and `just herdr-start` hits the same error. The Worker/Reviewer setup breaks on every fresh container, in the main checkout and in its worktrees. The same overwrite is why the git-identity step (tpl-010) can find an empty `~/.gitconfig` on first create.

The `includeIf` rules from ADR-0009 already solve the same problem for hooks by living in `/etc/gitconfig`, which VS Code never touches. Do the same for `safe.directory`.

In scope:
* In `base-image/Dockerfile`, next to the `includeIf` step, add system-level `safe.directory` entries (`git config --system --add safe.directory ...`) for the main workspace and its worktrees: `/workspaces/*`. Confirm that Git's trailing `/*` form covers both `/workspaces/<project>` and `/workspaces/<project>/.worktrees/<name>`, and add explicit extra patterns if it does not. Do **not** use a bare `*`: other repositories cloned inside the container must keep the ownership check. Keep `git config --system --list --show-origin` in the build log.
* `agent-container-init.sh`: keep the global `safe.directory` write as a harmless fallback for derived projects on an older base image, but skip it when the system config already covers the workspace, so `~/.gitconfig` gets no duplicate. Keep it idempotent.
* Bump `base-image/VERSION` and `ARG BASE_IMAGE_TAG` in `.devcontainer/Dockerfile` to the next version after `0.2.3` (`0.2.4` if no other bump landed since), and update the version in `explainer/index.html` (the drift check enforces it).
* Tests: a `bats` case that the init adds no redundant global entry when a system entry covers the workspace, and still adds one when none does. In `.github/workflows/base-image.yml`, extend the smoke test to assert that `git config --system --get-all safe.directory` is non-empty and that a root-owned directory under `/workspaces/` initialised with `git init` is usable by `dev` with an empty `HOME`.
* Add a short update note to ADR-0009 (no change to its decisions): system `safe.directory` rests on the same root-owned-config argument, with the trust implication stated. Any repository under `/workspaces/` is trusted for ownership checks, which matches how the bind-mounted workspace is already trusted for hooks.

Out of scope:
* Changing how VS Code copies `~/.gitconfig` (host-side setting, see ADR-0009).
* Building or tagging the image (a human gate follows).

## Acceptance Criteria

- [ ] `git config --system --get-all safe.directory` in the built image covers `/workspaces/<project>` and its `.worktrees/*` paths, and contains no bare `*`.
- [ ] With an empty `~/.gitconfig` (simulating VS Code's overwrite) and a root-owned workspace, `git status` and `git worktree add/list` succeed for `dev`.
- [ ] `agent-container-init` stays idempotent and adds no global duplicate when the system config covers the workspace; the existing `container-init.bats` safe.directory cases still pass, or are updated with the reason.
- [ ] `base-image/VERSION`, `BASE_IMAGE_TAG` and `explainer/index.html` agree on the new version, and `just check-template` passes.

## Verification

```bash
just check-template
git config --system --get-all safe.directory   # inside a container built from the new image
HOME=$(mktemp -d) git -C /workspaces/AgenticWork_Base status -s
```
