---
id: "001"
title: "Configure project toolchain, verification gate, CI, and architecture baseline"
status: pending
priority: high
dependencies: []
touches:
  - ".agentic-template"
  - "template.just"
  - "README.md"
  - ".github/"
  - ".devcontainer/Dockerfile"
  - "justfile"
  - "AGENTS.md"
  - "docs/architecture.md"
tags: ["setup", "onboarding"]
verify:
  - type: bash
    run: "taskmd validate ./tasks"
  - type: bash
    run: "just check"
  - type: assert
    check: "AGENTS.md Project Overview and docs/architecture.md placeholders are replaced with real project details"
---

# Configure Project Toolchain, Verification Gate, CI, and Architecture Baseline

## Reference

* Onboarding chore (no feature spec required; see `docs/adr/0001-agentic-development-workflow.md` and `docs/adr/0003-strict-isolation-and-hardening.md`).

## Context & Scope

Customize this template repository for the new project before starting feature development:
* **First**, run `just init-project` (ADR-0007) to strip the template-only files (`base-image/`, `template.just`, `template-ci.yml`, `base-image.yml`, `explainer/`, `docs/reviews/`, `tasks/template-repo-task/`, …), rewrite `.github/dependabot.yml`, and replace `README.md` with a project stub. Review the result with `git status` and commit it before the steps below. It refuses to run inside `AgenticWork_Base` itself or once `.agentic-template` is gone.
* Add the project's language toolchain (e.g., Python/uv, Rust, Go, .NET, Node packages) to `.devcontainer/Dockerfile` and keep `ARG BASE_IMAGE_TAG` pinned to a versioned `agentic-work-base:<version>` tag.
* Replace the fail-loud placeholder recipes (`fmt-check`, `lint`, `typecheck`, `test`) in `justfile` with real commands so `just check` passes cleanly.
* Enable the `project-checks` job in `.github/workflows/ci.yml` so GitHub Actions independently enforces `just check` on every PR.
* Replace template placeholders in `AGENTS.md` and `docs/architecture.md`.

Out of scope:
* Implementing product features (create a spec via `brainstorm-spec` first).

## Acceptance Criteria

- [ ] `just init-project` has been run and committed: `.agentic-template`, `template.just`, and `base-image/` no longer exist, and `README.md` describes this project.
- [ ] `.devcontainer/Dockerfile` installs the target project's language toolchain, pins a versioned base image tag, and rebuilds cleanly.
- [ ] `just check` runs real formatting, linting, type-checking, unit tests, and `taskmd validate`, exiting 0 on a clean repo.
- [ ] `.github/workflows/ci.yml` runs `just check` on pull requests and `main`.
- [ ] `AGENTS.md` Project Overview reflects the actual project name, purpose, and stack.
- [ ] `docs/architecture.md` captures the initial components, tech stack, and invariants.

## Verification

```bash
taskmd verify 001
```
