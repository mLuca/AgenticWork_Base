---
id: "tpl-013"
title: "Land the Dependabot Ubuntu digest bump (PR #23) as base image 0.2.3"
status: completed
priority: medium
dependencies: ["tpl-012"]
touches:
  - "base-image/Dockerfile"
  - "base-image/VERSION"
  - ".devcontainer/Dockerfile"
  - "explainer/"
tags: ["template-maintenance", "base-image", "dependencies", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-07
---

# Land the Dependabot Ubuntu Digest Bump (PR #23) as Base Image `0.2.3`

## Reference

* PR #23 `chore(base-image): bump ubuntu from d66b366 to a8417de` (branch `dependabot/docker/base-image/ubuntu-a8417de`)
* `docs/adr/0005-github-token-tiers-and-pin-automation.md` (Dependabot digest pins; the version bump rides in the same PR)
* ADR-0004 / ADR-0007 (any change under `base-image/` bumps `VERSION`; `base-image/vX.Y.Z` tags)

## Context & Scope

PR #23 only changes the pinned `FROM ubuntu:26.04@sha256:...` digest in `base-image/Dockerfile`. Its check `Base Image Pin & Version Checks` fails because `base-image/VERSION` did not change. The version-bump check diffs `main..HEAD` of the PR, so the bump must be part of the same change: bumping `VERSION` on `main` first would not fix PR #23. Therefore this task builds on the Dependabot branch instead of branching from `main`.

Dependabot's own pin check (`check-image-pin`) must keep passing, and the image must still build (the smoke build in `base-image.yml` already passes on PR #23).

In scope:
* Branch `task/tpl-013-ubuntu-digest-bump` from **`origin/dependabot/docker/base-image/ubuntu-a8417de`** (not `main`), so the digest change is carried over unchanged. Merge `main` into the branch first if it is behind (no rebase of shared history).
* Set `base-image/VERSION` to `0.2.3` and `ARG BASE_IMAGE_TAG=0.2.3` in `.devcontainer/Dockerfile`.
* Update every `0.2.2` reference in `explainer/index.html` to `0.2.3` (the drift check in `just check-template` enforces this); do not touch the `0.2.2` fixture strings in `tests/` unless a test fails.
* Open the PR from the task branch. After it is open, **close PR #23** with a comment pointing to the new PR, so Dependabot does not keep a competing branch. If Dependabot opens a new PR for a later digest, repeat this procedure.

Out of scope:
* Building or tagging the image (`tpl-014`, human gate).
* Any other change under `base-image/`.

## Acceptance Criteria

- [ ] The task branch contains the digest change from PR #23 unchanged, plus `VERSION` = `0.2.3`, `BASE_IMAGE_TAG=0.2.3`, and no stale `0.2.2` in `explainer/index.html`.
- [ ] `just check-template` passes, including `Base Image Pin & Version Checks` in CI (`0.2.2 -> 0.2.3` is a strict increase).
- [ ] The PR's smoke build job passes, and PR #23 is closed in favour of it.

## Verification

```bash
just check-template
git diff origin/main -- base-image/Dockerfile   # only the FROM digest line changes
cat base-image/VERSION                           # 0.2.3
```
