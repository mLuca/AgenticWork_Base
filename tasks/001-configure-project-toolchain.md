---
id: "001"
title: "Configure project toolchain, verification gate, and architecture baseline"
status: pending
priority: high
dependencies: []
touches: [".devcontainer/Dockerfile", "justfile", "AGENTS.md", "docs/architecture.md"]
tags: ["setup", "onboarding"]
---

# Configure Project Toolchain, Verification Gate, and Architecture Baseline

## Spec Reference

* Initial project onboarding task (derived from `docs/adr/0001-agentic-development-workflow.md`).

## Context & Scope

Customize this template repository for the new project before starting feature development:
* Add the project's language toolchain (e.g., Python/uv, Rust, Go, .NET, Node packages) to `.devcontainer/Dockerfile`.
* Wire real formatter, linter, typechecker, and test commands into `justfile` under `just check`.
* Replace template placeholders in `AGENTS.md` and `docs/architecture.md`.

Out of scope:
* Implementing product features (create a spec via `brainstorm-spec` first).

## Acceptance Criteria

- [ ] `.devcontainer/Dockerfile` installs the target project's language toolchain and rebuilds cleanly.
- [ ] `just check` runs real formatting, linting, type-checking, unit tests, and `taskmd validate`, exiting 0 on a clean repo.
- [ ] `AGENTS.md` Project Overview reflects the actual project name, purpose, and stack.
- [ ] `docs/architecture.md` captures the initial components, tech stack, and invariants.

## Verification

```bash
taskmd validate
just check
```

## Worklog

<!-- Append timestamped Worker and Reviewer entries below -->
