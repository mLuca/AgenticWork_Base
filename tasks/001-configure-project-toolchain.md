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
  - ".agenticwork.json"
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
* **First**, run `just init-project` (ADR-0007) to strip the template-only files (`base-image/`, `template.just`, `template-ci.yml`, `base-image.yml`, `explainer/`, `docs/reviews/`, the template's own spec and rulesets, `tasks/template-repo-task/`, …), rewrite `.github/dependabot.yml`, and replace `README.md` with a project stub. Review the result with `git status` and commit it before the steps below. It refuses to run inside `AgenticWork_Base` itself or once `.agentic-template` is gone.
* **Human step, on the host** (after `just init-project` is committed and pushed): GitHub does not copy rulesets or repository settings from the template, so run `just setup-github` (without `just`: `bash scripts/setup-github.sh`; `--dry-run` shows the plan) with your own `gh` login. It protects `main` with `.github/rulesets/main.json` and prints how to create the agents' token. Create the token as printed and put it into `.env` as `GH_TOKEN=...`. If it exits 3, the plan has no rulesets (private repository on GitHub Free): the project stays on Tier 0, without a token. Agents cannot do this step; it refuses to run in the container.
* Add the project's language toolchain (e.g., Python/uv, Rust, Go, .NET, Node packages) to `.devcontainer/Dockerfile` and keep `ARG BASE_IMAGE_TAG` pinned to a versioned `agentic-work-base:<version>` tag.
* Replace the fail-loud placeholder recipes (`fmt-check`, `lint`, `typecheck`, `test`) in `justfile` with real commands so `just check` passes cleanly.
* Enable the `project-checks` job in `.github/workflows/ci.yml` so GitHub Actions independently runs `just check` on every PR.
* **Make that job a required check on `main`** (skip this on Tier 0, where the plan has no rulesets). Until then a PR can be merged although `just check` is red, because `.github/rulesets/main.json` requires only the template's two checks:
  1. In the same change, add the job's `name:` to `required_status_checks` in `.github/rulesets/main.json`, spelled exactly as in `ci.yml`. The number is the ID of the GitHub Actions app, so no other app can report the check. With the default name:
     ```json
     { "context": "Project Verification Gate (just check)", "integration_id": 15368 }
     ```
  2. **Human step, on the host**, after that change is merged and pulled: run `just setup-github` again. It updates the existing `PRs for main` ruleset. Not earlier: a required check that no job reports blocks every PR, and the script warns if the name has not reported on `main` yet.
* **Review `.agenticwork.json`** (ADR-0014), which still holds the template's own values. `just check` validates it, and a change takes effect once it is merged to `main`:
  * `pr.ci_timeout_minutes`: how long `just pr-status` waits. The template's 50 minutes suit its container image build; set it comfortably above your own CI's usual duration.
  * `pr.gate_paths`: replace `base-image`, which no longer exists, with the files that decide what your checks prove: manifests (`package.json`, `pyproject.toml`), linter, formatter and type-checker configs, and test directories other than `tests/`. The PR body then lists changes to them under **Gate changes**. `justfile`, `scripts/`, `tests/`, `.github/` and `.agenticwork.json` itself are always listed.
  * `agents.worker` and `agents.reviewer`: the CLIs you logged in to. Different ones give a more independent review.
  * `pr.max_open`, `pr.ready_on_green` and `verify.timeout_seconds`: keep them unless you have a reason to change them.
* Replace template placeholders in `AGENTS.md` and `docs/architecture.md`.

Out of scope:
* Implementing product features (create a spec via `brainstorm-spec` first).

## Acceptance Criteria

- [ ] `just init-project` has been run and committed: `.agentic-template`, `template.just`, and `base-image/` no longer exist, and `README.md` describes this project.
- [ ] Human: `just setup-github` has been run on the host and the token is in `.env`, or it reported that the project stays on Tier 0.
- [ ] `.devcontainer/Dockerfile` installs the target project's language toolchain, pins a versioned base image tag, and rebuilds cleanly.
- [ ] `just check` runs real formatting, linting, type-checking, unit tests, and `taskmd validate`, exiting 0 on a clean repo.
- [ ] `.github/workflows/ci.yml` runs `just check` on pull requests and `main`.
- [ ] `.github/rulesets/main.json` requires the `project-checks` job by its exact name with `integration_id` 15368, and (human) `just setup-github` has been rerun on the host after the merge; or the project stays on Tier 0.
- [ ] `.agenticwork.json` fits this project: the CI wait matches its CI, and `pr.gate_paths` names its manifests and linter configs instead of `base-image`.
- [ ] `AGENTS.md` Project Overview reflects the actual project name, purpose, and stack.
- [ ] `docs/architecture.md` captures the initial components, tech stack, and invariants.

## Verification

```bash
taskmd verify 001
```
