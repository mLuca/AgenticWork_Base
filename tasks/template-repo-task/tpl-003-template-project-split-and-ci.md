---
id: "tpl-003"
title: "Split template.just and template-ci.yml, add just init-project, and fix justfile/CI bugs"
status: completed
priority: high
dependencies: ["tpl-001", "tpl-007"]
touches:
  - "justfile"
  - "template.just"
  - ".agentic-template"
  - ".github/workflows/"
  - "scripts/validate-jsonc.js"
  - "tasks/001-configure-project-toolchain.md"
tags: ["template-maintenance", "adr-0007", "ci", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-02
---

# Split `template.just` & `template-ci.yml`, Add `just init-project`, and Fix `justfile`/CI Bugs

## Reference

* `docs/adr/0007-template-project-split-and-init.md`
* `docs/reviews/2026-12-02-template-review.md` (Bugs #9, #10, #12, #14, #15; Structure #5; CI `timeout-minutes`)

## Context & Scope

In scope:
* Move template-only recipes (`check-template`, `check-image-pin`, `check-image-version-bump`) into `template.just`, loaded from `justfile` via `import? 'template.just'`.
* Add template-scoped dispatch recipes to `template.just`, because `tasks/001-configure-project-toolchain.md` stays `pending` / `high` in this repo forever (it exists for derived projects) and plain `taskmd next` / `taskmd tracks` would always recommend it first:
  * `just next-template` wraps `taskmd next` filtered to tag `template-maintenance`.
  * `just tracks-template` wraps `taskmd tracks` with the same filter.
  * Confirm the exact flag form against `taskmd next --help` / `taskmd tracks --help` (`--tag template-maintenance` or `--filter tag=template-maintenance`). If `tracks` cannot filter, use `taskmd -d tasks/template-repo-task tracks`, and note it in the recipe comment.
* Add `.agentic-template` marker file and implement `just init-project` (in `template.just` or `scripts/init-project.sh` deleted by itself) that:
  * Refuses to run unless `.agentic-template` exists AND refuses if `git remote get-url origin` points to `AgenticWork_Base`.
  * Deletes template-only paths: `base-image/`, `template.just`, `.github/workflows/template-ci.yml`, `.github/workflows/base-image.yml`, `scripts/build-base-image.*`, `explainer/`, `docs/reviews/`, `tasks/template-repo-task/`, `tasks/.worklogs/`, and `.agentic-template`.
  * Rewrites `.github/dependabot.yml` to keep only `github-actions`, and writes a clean derived-project `README.md` stub referencing the pinned `base-image/vX.Y.Z` tag.
  * Preserves ADRs `0001`–`0008` and `tasks/001-configure-project-toolchain.md`.
* Split `.github/workflows/template-ci.yml` (template-only checks: `base-image/Dockerfile` `hadolint`, `check-image-pin`, monotonic `check-image-version-bump` on both `pull_request` and `push` to `main`) from `.github/workflows/ci.yml` (derived-project checks: `.devcontainer/Dockerfile` `hadolint`, `lint-shell`, `validate-tasks`, JSON validation, and commented-out `project-checks`).
* Fix `justfile` / CI bugs:
  * Replace fragile `grep` JSONC stripping in `validate-json` (#9) with `scripts/validate-jsonc.js`: a small **zero-dependency** Node.js state machine that tracks strings and escapes, strips `//` line comments and `/* */` block comments outside strings, removes trailing commas before `}` / `]` (including ones separated by whitespace or comments), and then calls `JSON.parse()`, exiting non-zero with the file name and parse error. No `npm install`, no `npx`, no network: Node already ships in the base image and on GitHub runners. The script stays in derived projects, because `ci.yml`'s JSON validation uses it.
  * Use `git ls-files '*.sh' .githooks/` in `lint-shell` (#10).
  * Enforce strict semver increase via `sort -V` in `check-image-version-bump` (#12).
  * Include `hadolint` in `check-template` (#14).
  * Quote `{{quote(worker)}}` and `{{quote(reviewer)}}` in `herdr-start` (#15).
  * Add `timeout-minutes` to all CI jobs and smoke-test `herdr workspace create` + `jq -er` paths in `base-image.yml`.
* Update `tasks/001-configure-project-toolchain.md` to include running `just init-project` as its first onboarding step.

Out of scope:
* `just active`, `just handoff`, `just verdict`, `just record-verdict`, and the `approved`-tag CI check (`tpl-004`).

## Acceptance Criteria

- [ ] `just check-template` runs `validate-tasks`, `lint-shell` (via `git ls-files`), `validate-json` (via `scripts/validate-jsonc.js`), `hadolint`, and `check-image-pin`.
- [ ] `scripts/validate-jsonc.js` has no dependencies (`require`/`import` of Node built-ins only), and accepts `.devcontainer/devcontainer.json` with a trailing `// comment`, a `/* */` block, and a trailing comma, while still rejecting malformed JSON.
- [ ] `just next-template` never recommends task `001`, and `just tracks-template` lists only `tpl-*` tasks.
- [ ] `check-image-version-bump` rejects equal or lower versions (`sort -V`) and runs on both `pull_request` and `push` to `main`.
- [ ] `just init-project` refuses inside `AgenticWork_Base`, and in a fresh derived repo strips all template-only paths cleanly (leaving `tasks/001-configure-project-toolchain.md` and ADRs `0001`–`0008` intact).
- [ ] Both `.github/workflows/ci.yml` and `.github/workflows/template-ci.yml` have `timeout-minutes` and pass cleanly in `AgenticWork_Base`.
- [ ] `.github/workflows/base-image.yml` smoke-tests `herdr workspace create` and the `jq -er` pane-ID paths inside the built image.

## Verification

```bash
just check-template
```
