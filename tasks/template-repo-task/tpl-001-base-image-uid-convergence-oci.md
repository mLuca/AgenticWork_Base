---
id: "tpl-001"
title: "Fix base image UID 1000, config convergence, hadolint/bats tooling, and OCI labels"
status: completed
priority: high
dependencies: []
touches:
  - "base-image/"
  - ".devcontainer/"
  - "scripts/build-base-image.ps1"
  - "scripts/build-base-image.sh"
  - ".github/workflows/base-image.yml"
  - ".githooks/pre-push"
  - "docs/adr/"
  - "AGENTS.md"
  - "README.md"
tags: ["template-maintenance", "base-image", "adr-0007", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "The base-image.yml CI job on this task's PR builds 0.2.1 via scripts/build-base-image.sh and passes its image assertions (dev UID/GID 1000, no ubuntu user, hadolint + bats present, OCI revision/version labels, /etc/gitconfig hooksPath includeIf rules)"
completed_at: 2026-12-02
---

# Fix Base Image UID 1000, Config Convergence, Tooling, and OCI Labels

## Reference

* `docs/reviews/2026-12-02-template-review.md` (Bugs #1, #3, #4, #13, #14, #16)
* `docs/adr/0007-template-project-split-and-init.md` (Decision 3: `BASE_IMAGE` + `BASE_IMAGE_TAG`, OCI labels)

## Context & Scope

In scope:
* Remove Ubuntu's default `ubuntu` user (UID 1000) in `base-image/Dockerfile` and create `dev` with UID/GID `1000` so native Linux and WSL2 DevContainers can write to bind-mounted workspaces cleanly.
* Install pinned + SHA256-verified `hadolint` and `bats` in `base-image/Dockerfile` so local `just check-template` matches CI and shell scripts can be unit-tested inside the container.
* Update `base-image/agent-container-init.sh` to:
  * Merge managed keys (e.g., `permissions.deny` via `jq`) into existing `agy` `settings.json` (and version/converge managed defaults for `codex`) instead of skipping when the file already exists.
  * Chain `PROMPT_COMMAND="history -a${PROMPT_COMMAND:+; $PROMPT_COMMAND}"` rather than overwriting it.
* Scope `core.hooksPath=.githooks` with `[includeIf "gitdir:/workspaces/"]` and `[includeIf "gitdir:/tmp/herdr-review/"]` rules written into the **system** `/etc/gitconfig` at image build time (in `base-image/Dockerfile`, as root), and remove the global `GIT_CONFIG_*` entries from `.devcontainer/devcontainer.json`. Do **not** use `~/.gitconfig`: Dev Containers may copy the host `.gitconfig` over it, and agents can edit it, whereas `/etc` is not writable at runtime (no `sudo`).
* Update `scripts/build-base-image.ps1` and `scripts/build-base-image.sh` to stamp `--label org.opencontainers.image.revision=<git-sha>` and `--label org.opencontainers.image.version=<VERSION>`.
* Make `.github/workflows/base-image.yml` build through `scripts/build-base-image.sh` (so CI images carry the same labels) and extend its smoke test to assert every image-level acceptance criterion below. Agents run inside the container and cannot build or inspect images, so CI is where these criteria are verified.
* Switch `.devcontainer/Dockerfile` to `ARG BASE_IMAGE=agentic-work-base` + `ARG BASE_IMAGE_TAG=0.2.1` (`FROM ${BASE_IMAGE}:${BASE_IMAGE_TAG}`) and bump `base-image/VERSION` to `0.2.1`.

Out of scope:
* Splitting `template.just` / `template-ci.yml` (`tpl-003`) or writing the `bats` test suite (`tpl-005`).
* Building, tagging, and adopting the `0.2.1` image locally: that is the human step `tpl-007`, which runs after this task merges.

## Acceptance Criteria

Verified by the `base-image.yml` CI job on this task's PR:
- [ ] Container user `dev` has `uid=1000` and `gid=1000`, and no `ubuntu` user remains.
- [ ] `hadolint --version` and `bats --version` succeed inside the built image.
- [ ] `docker inspect` reports `org.opencontainers.image.revision` and `org.opencontainers.image.version` on the image built by `scripts/build-base-image.sh`.
- [ ] `git config --system --list` inside the image shows the `includeIf` rules, and `core.hooksPath` resolves to `.githooks` for a repo under `/workspaces/` but is unset for a repo under `/home/dev/`.
- [ ] No agent CLI binary resolves into a mounted auth volume (review bug #4). The vendor installers are unpinned, so an upstream change that moved a binary under a volume would silently freeze it at its first-installed version on existing projects. The smoke test fails if, for any of `herdr agy claude codex`, `readlink -f "$(command -v "$bin")"` starts with `/home/dev/.gemini/`, `/home/dev/.claude/`, or `/home/dev/.codex/`.

Verified in the container or by review:
- [ ] Re-running `agent-container-init.sh` merges new managed `agy` deny rules into an existing `settings.json` while preserving unrelated user keys.
- [ ] `PROMPT_COMMAND` is appended cleanly instead of overwritten.
- [ ] `.devcontainer/devcontainer.json` no longer sets `GIT_CONFIG_*`, and nothing writes to the host `.git/config`.
- [ ] `base-image/VERSION` is `0.2.1` and `.devcontainer/Dockerfile` pins `BASE_IMAGE` + `BASE_IMAGE_TAG=0.2.1`.
- [ ] `just check-template` passes in the current (0.2.0) container.

## Verification

```bash
# Inside the current devcontainer (agents):
just check-template
# On the PR (CI): the "Base Image Smoke Build" job must pass.
```
