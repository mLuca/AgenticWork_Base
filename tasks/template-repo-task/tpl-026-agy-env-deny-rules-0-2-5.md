---
id: "tpl-026"
title: "Deny .env reads in agy's baked-in settings and bump the base image to 0.2.5"
status: completed
priority: low
dependencies: ["tpl-014"]
touches:
  - "base-image/agent-container-init.sh"
  - "base-image/VERSION"
  - ".devcontainer/Dockerfile"
  - "tests/container-init.bats"
  - "explainer/"
tags: ["template-maintenance", "agent-prs", "base-image", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/container-init.bats"
completed_at: 2026-12-27
---

# Deny `.env` Reads for `agy` (Base Image `0.2.5`)

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.1 (soft guard), §6
* `docs/adr/0012-agent-published-draft-prs.md` Decision 2 and Follow-up

## Context & Scope

`agy`'s deny list is merged into `~/.gemini/antigravity-cli/settings.json` by `base-image/agent-container-init.sh` (`AGY_MANAGED`, `command(...)` rules), so changing it needs a base-image version bump and a human rebuild. Low priority: if another base-image change comes up first, fold this one into it.

In scope:
* Add `command(cat .env)` (and any other literal-prefix forms that read `.env`, e.g. `command(cat ./.env)`) to `AGY_MANAGED`'s deny list. Keep the existing merge behaviour (user entries preserved, no duplicates).
* Bump `base-image/VERSION`, `ARG BASE_IMAGE_TAG` in `.devcontainer/Dockerfile` and the version in `explainer/index.html` to `0.2.5`.
* Update the `agy` row of the explainer's safety table, which still says "not yet the `.env` rule" (promoted from `tpl-024`).
* `tests/container-init.bats`: the new rules appear once after repeated init runs, alongside existing user rules.

Out of scope:
* Building and adopting the image: `tpl-027`.

## Acceptance Criteria

* [ ] The `agy` settings deny `.env` reads, idempotently.
* [ ] Version bumped to `0.2.5` consistently (`check-image-version-bump`, explainer drift check).
* [ ] The explainer's safety table lists the `agy` `.env` rule as in place.
* [ ] `just check-template` passes.

## Verification

* `bats tests/container-init.bats`
* `just check-template`
