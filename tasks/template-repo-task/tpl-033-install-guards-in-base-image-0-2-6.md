---
id: "tpl-033"
title: "Install the rendered deny rules in base image 0.2.6 as root-owned files"
status: completed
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
tags: ["template-maintenance", "guards", "base-image", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/render-guards.bats tests/container-init.bats"
completed_at: 2026-12-28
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
* **`PROMPT_COMMAND` no longer exported,** a small unrelated fix that shares this image release. The line that `agent-container-init.sh` writes to `.bashrc` exports the variable. VS Code's terminal then sets it to its own function `__vsc_prompt_cmd_original`, and a Herdr server started there passes that name on to its panes, but not the function. Every prompt in a pane prints `bash: __vsc_prompt_cmd_original: command not found`. The new line sets the variable without `export` and ends with `export -n PROMPT_COMMAND`, because VS Code can start the shell with the variable already exported. The init script replaces the line written by `0.2.5` in an existing `.bashrc`, as it already does for the older one.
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
* [ ] After the written `.bashrc` line runs in a shell that inherited an exported `PROMPT_COMMAND`, the shell still has `history -a` once, followed by the inherited hook, and a child process no longer gets the variable. The line works the same when it runs twice.
* [ ] After two init runs, a `.bashrc` holding the line from `0.2.5` or from `0.2.0` and earlier has only the new line in its place.
* [ ] The version is `0.2.6` everywhere (`check-image-version-bump`, `check-image-pin`, explainer drift check).
* [ ] `just check-template` passes.

## Verification

* `bats tests/render-guards.bats tests/container-init.bats`
* `just check-template`
* This PR's **Gate changes** may not list `base-image/` yet (that comes with `tpl-037`), so point the human to it in the PR report.
* CI's `Build and verify agentic-work-base` job is green: it is the first real build of the new Dockerfile steps.
