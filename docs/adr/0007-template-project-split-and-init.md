# ADR-0007: Delete-Only Template/Project Split (`just init-project`) and GHCR-Ready Base Image Reference

* **Status:** Accepted
* **Date:** 2026-12-02

---

## Context

Because GitHub Template Repositories copy all files once into each new project, every derived project currently inherits template-only infrastructure: `base-image/`, `.github/workflows/base-image.yml` (a weekly image build), Dependabot rules for `/base-image`, `check-template` recipes, `explainer/`, and `docs/reviews/`.

This causes every derived project to become a drifting fork of the base image source, wastes weekly CI minutes per project, and risks multiple project forks overwriting the same local `agentic-work-base:<version>` Docker tag.

Publishing the base image to GHCR now is premature for a single-developer setup: the image bundles vendor-installed CLIs (`claude`, `agy`) whose redistribution terms favor a private package, which adds `docker login ghcr.io` on every host, a multi-arch publish workflow with `packages: write`, and private-package storage/bandwidth management.

## Decision

1. **Keep `AgenticWork_Base` as the sole source of the base image and template infrastructure, and make stripping derived projects delete-only:**
   * Isolate template-only `just` recipes (`check-template`, `check-image-pin`, `check-image-version-bump`) into `template.just`, loaded from `justfile` via `import? 'template.just'` (a silent no-op once deleted).
   * Isolate template-only CI checks (base-image `hadolint`, `check-image-pin`, `check-image-version-bump`) into `.github/workflows/template-ci.yml`.
   * Keep `.github/workflows/ci.yml` for checks shared by derived projects: `.devcontainer/Dockerfile` `hadolint`, `lint-shell`, `validate-tasks`, JSON validation, and the ADR-0006 `completed`-requires-`approved` check. Keep the `project-checks` (`just check`) job **commented out** in `ci.yml` until Task `001` enables it in a derived project, so `ci.yml` stays green in `AgenticWork_Base` itself (where placeholder `just check` intentionally fails).
   * Make `lint-shell` discover scripts dynamically via `git ls-files '*.sh' .githooks/` so deleting template scripts never breaks linting.
2. **Provide `just init-project` (run during Task `001`):**
   * Guard against accidental execution inside `AgenticWork_Base` itself by requiring a marker file (`.agentic-template`, deleted on completion) **and** refusing to run if `git remote get-url origin` points to `AgenticWork_Base`.
   * Delete template-only paths: `base-image/`, `template.just`, `.github/workflows/template-ci.yml`, `.github/workflows/base-image.yml`, `scripts/build-base-image.*`, `explainer/`, `docs/reviews/`, `tasks/template-repo-task/`, `tasks/.worklogs/`, and `.agentic-template`.
   * Store `AgenticWork_Base`'s own maintenance tasks under `tasks/template-repo-task/` using dedicated IDs (`tpl-001`, `tpl-002`, …) so `taskmd` dogfooding works cleanly in the template repo while `just init-project` removes them via delete-only cleanup—leaving derived projects with only `tasks/001-configure-project-toolchain.md` and numeric IDs starting cleanly at `002`.
   * Rewrite `.github/dependabot.yml` (the one shared file that cannot simply be deleted) from a short heredoc keeping only the `github-actions` ecosystem, and replace `README.md` with a clean project README stub documenting how to build the pinned base image on a fresh machine.
   * **Keep ADRs `0001`–`0008`** in derived projects so agents and humans retain the rationale for the workflow they still follow.
3. **Tag base image releases, stamp OCI revision metadata, and keep a future GHCR move to one line:**
   * Tag base image releases in `AgenticWork_Base` (e.g., `base-image/v0.2.1`) so any new machine can check out that exact tag and run `scripts/build-base-image.*`.
   * Have `scripts/build-base-image.{sh,ps1}` stamp built images with `--label org.opencontainers.image.revision=<git-sha>` and `--label org.opencontainers.image.version=<VERSION>` so any local `agentic-work-base:<version>` tag can be traced back to the exact template commit it came from.
   * Structure `.devcontainer/Dockerfile` with `ARG BASE_IMAGE=agentic-work-base` and `ARG BASE_IMAGE_TAG=<version>` (`FROM ${BASE_IMAGE}:${BASE_IMAGE_TAG}`), so migrating later to a published GHCR image pinned by digest requires changing only one `ARG`.

## Alternatives Considered

1. **Publish `agentic-work-base` to GHCR now:** Deferred until multiple machines or teammates make local builds painful; the `BASE_IMAGE` / `BASE_IMAGE_TAG` split makes that migration trivial when needed.
2. **Keep template files in every derived project:** Rejected because it forks the Dockerfile per project and runs redundant weekly Docker builds across every repo.
3. **In-place YAML/justfile editing script:** Rejected as brittle compared to file-level separation (`template.just`, `template-ci.yml`) and delete-only cleanup.

## Consequences

* **Positive:** Derived projects stay lean with zero forked Dockerfiles or wasted weekly image builds; `AgenticWork_Base` stays green in CI without enabling placeholder `just check`; local images are traceable to exact Git commits via OCI labels; switching to GHCR later is a one-line `ARG` change.
* **Negative / Tradeoffs:** A new developer machine must clone `AgenticWork_Base` at the documented `base-image/vX.Y.Z` tag and run `scripts/build-base-image.*` once before opening a derived project's DevContainer. When that becomes annoying, move to GHCR.
