---
id: "tpl-033"
title: "Install the rendered deny rules in base image 0.2.6 as root-owned files"
status: pending
priority: high
dependencies: ["tpl-032"]
touches:
  - "base-image/"
  - ".devcontainer/Dockerfile"
  - "scripts/render-guards.sh"
  - "tests/render-guards.bats"
  - "tests/container-init.bats"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "guards", "base-image"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/render-guards.bats tests/container-init.bats"
---

# Rendered Deny Rules in the Base Image (`0.2.6`)

## Spec Reference

* `docs/specs/0002-agent-agnostic-guards.md` §4.3, §4.7 step 1, §7 (Phase 1)
* `docs/adr/0013-agent-agnostic-guards.md` Decision 1

## Context & Scope

The build context is `base-image/`, so the image can't read `.agents/guards.json`. The rendered files are therefore committed under `base-image/guards/` and compared with the source by the drift test.

In scope:
* **`render-guards.sh --write`:** writes `.claude/settings.json`'s deny list and, if `base-image/` exists, every file under `base-image/guards/`. Derived projects have no `base-image/`.
* **`base-image/Dockerfile`:** copies the files as root, mode `0644`, to `/etc/claude-code/managed-settings.json`, `/etc/codex/requirements.toml`, and a system path for the `agy` rules that the init script reads.
* **Checks in the Dockerfile,** so the build fails if they don't hold: each file is a regular file owned by `root:root`; after `USER dev`, neither the files nor their directories are writable, and `codex features list` succeeds. That command needs no login and fails with a clear message if `requirements.toml` has a syntax error or a decision Codex doesn't allow. The workflow file `.github/workflows/base-image.yml` stays unchanged, because the agents' token can't push workflow changes.
* **`agent-container-init.sh`:** reads the `agy` rules from that path instead of the inline deny list, and replaces the placeholder with the workspace path it gets as its argument. The merge behavior stays: user entries are kept, nothing is duplicated, and invalid settings are backed up. The path can be overridden for tests, like `AGENT_SKILLS_DIR`.
* **Version `0.2.6`** in `base-image/VERSION`, `ARG BASE_IMAGE_TAG` and the explainer.
* **Docs:** the explainer's safety table and `README.md`'s token paragraph, which says that Codex has no deny rule. Codex gets command rules, but still can't deny file reads. Name the known gap that a recursive `grep` prints a denied file's lines.

Out of scope:
* Building and adopting the image, and the live checks: `tpl-034`.
* Removing the old, narrower `agy` rules from existing volumes. The new families already include them.

## Acceptance Criteria

* [ ] The drift test compares every file under `base-image/guards/` with its rendering.
* [ ] The image build fails if a rule file is missing, not a regular root-owned file, or writable by `dev`, or if Codex rejects `requirements.toml`.
* [ ] After two init runs, the `agy` settings hold each managed rule once, with the absolute workspace path and no placeholder left, next to existing user rules.
* [ ] A missing `agy` rules file stops the init script with a clear error instead of seeding an empty deny list.
* [ ] The version is `0.2.6` everywhere (`check-image-version-bump`, `check-image-pin`, explainer drift check).
* [ ] `just check-template` passes.

## Verification

* `bats tests/render-guards.bats tests/container-init.bats`
* `just check-template`
* This PR's **Gate changes** may not list `base-image/` yet (that comes with `tpl-037`), so point the human to it in the PR report.
* CI's `Build and verify agentic-work-base` job is green: it is the first real build of the new Dockerfile steps.
