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
* **First**, run `just init-project` (ADR-0007) to strip the template-only files (`base-image/`, `template.just`, `template-ci.yml`, `base-image.yml`, `explainer/`, `docs/reviews/`, the template's own specs and rulesets, `tasks/template-repo-task/`, …), rewrite `.github/dependabot.yml`, and replace `README.md` with a project stub. Review the result with `git status` and commit it before the steps below. It refuses to run inside `AgenticWork_Base` itself or once `.agentic-template` is gone.
* **Human decision, before `just setup-github`:** set `github.tier` and `github.merge_gate` in `.agenticwork.json` (ADR-0014). `just init-project` keeps the template's file, so without this step the project gets the template's choice. Commit and push it, for example together with the result of `just init-project`: `setup-github` applies what its own checkout declares, and the recipes read `main`.
  * `github.tier`, the most the recipes may do with a token: `0` never uses one, `1` only reads PRs and CI, `2` (default) lets agents publish draft PRs.
  * `github.merge_gate`, what GitHub requires for a merge into `main`. In both cases no agent in the container ever approves or merges: the human does, or an assistant on the host in Captain mode, if this project allows it (`captain.allowed`, see the review of the file below):
    * `human` (default): a PR with green checks. It needs only your own account. The agents' token could merge such a PR too; only their rules forbid it.
    * `approval`: an approval from your account as well, which the agents' token can't give. Recommended for public or shared projects. It needs a second GitHub account for the agents, and it is meant for tier 2: on tiers 0 and 1 you open every PR yourself, and can't approve your own.
* **Human step, on the host** (after `just init-project` and the two settings are committed and pushed): GitHub does not copy rulesets or repository settings from the template, so run `just setup-github` (without `just`: `bash scripts/setup-github.sh`; `--dry-run` shows the plan) with your own `gh` login. It protects `main` with `.github/rulesets/main.json`, with `approval` also with `.github/rulesets/approval-main.json`, and prints the token steps for the declared tier and gate. Follow them and put the token into `.env` as `GH_TOKEN=...`:
  * Tier 0: no token. Tier 1: a fine-grained token that only reads.
  * Tier 2 with `human`: a fine-grained token of your own account, for this repository only.
  * Tier 2 with `approval`: a classic token of a **machine user**, a second GitHub account that you control and only the agents use. Give it write access to this repository, never admin, and accept the invitation as that account. Signed in as that account, create the token with only the scope `public_repo` (public repository) or `repo` (private), expiring in at most 90 days. Such a token reaches every repository the account can write to, so invite it only to projects run with agents.

  If it exits 3, the plan has no rulesets (private repository on GitHub Free). Tier 2 and `approval` are not possible there: declare `github.tier` 0 or 1 and `github.merge_gate` `human`. Agents cannot do this step; it refuses to run in the container.
* Add the project's language toolchain (e.g., Python/uv, Rust, Go, .NET, Node packages) to `.devcontainer/Dockerfile` and keep `ARG BASE_IMAGE_TAG` pinned to a versioned `agentic-work-base:<version>` tag.
* Replace the fail-loud placeholder recipes (`fmt-check`, `lint`, `typecheck`, `test`) in `justfile` with real commands so `just check` passes cleanly.
* Enable the `project-checks` job in `.github/workflows/ci.yml` so GitHub Actions independently runs `just check` on every PR.
* **Make that job a required check on `main`** (skip this if `setup-github` exited 3, because the plan has no rulesets). Until then a PR can be merged although `just check` is red, because `.github/rulesets/main.json` requires only the template's two checks:
  1. In the same change, add the job's `name:` to `required_status_checks` in `.github/rulesets/main.json`, spelled exactly as in `ci.yml`. The number is the ID of the GitHub Actions app, so no other app can report the check. With the default name:
     ```json
     { "context": "Project Verification Gate (just check)", "integration_id": 15368 }
     ```
  2. **Human step, on the host**, after that change is merged and pulled: run `just setup-github` again. It updates the existing `PRs for main` ruleset. Not earlier: a required check that no job reports blocks every PR, and the script warns if the name has not reported on `main` yet.
* **Review `.agenticwork.json`** (ADR-0014), which still holds the template's own values. `just check` validates it, and a change takes effect once it is merged to `main`:
  * `pr.ci_timeout_minutes`: how long `just pr-status` waits. The template's 50 minutes suit its container image build; set it comfortably above your own CI's usual duration.
  * `pr.gate_paths`: replace `base-image`, which no longer exists, with the files that decide what your checks prove: manifests (`package.json`, `pyproject.toml`), linter, formatter and type-checker configs, and test directories other than `tests/`. The PR body then lists changes to them under **Gate changes**. `justfile`, `scripts/`, `tests/`, `.github/` and `.agenticwork.json` itself are always listed.
  * `agents.worker` and `agents.reviewer`: the CLIs you logged in to. Different ones give a more independent review.
  * `github.tier` and `github.merge_gate`: chosen above. To change them later, merge the change, pull it on the host and run `just setup-github` again. Going back from `approval` to `human` deletes the approval ruleset only with `just setup-github --yes`, and the token has to be replaced as well.
  * `captain.allowed` (human decision, ADR-0015): set it to `false`, or remove it, unless you want Captain mode in this project. The built-in default is `false`, but the template's file may say `true`, and `just init-project` keeps that file. `true` permits an assistant on the host to approve and merge PRs with your GitHub login, once you ask for it in the chat. Before you allow it, read "Buddy and Captain Mode" in `AGENTS.md` §3 and "Consequences" in `docs/adr/0015-host-assistant-modes.md`: a change can then reach `main` without a human having seen it. `true` needs the merge gate `approval`; with `human`, `just check` fails.
  * `pr.max_open`, `pr.ready_on_green` and `verify.timeout_seconds`: keep them unless you have a reason to change them.
* Replace template placeholders in `AGENTS.md` and `docs/architecture.md`.

Out of scope:
* Implementing product features (create a spec via `brainstorm-spec` first).

## Acceptance Criteria

- [ ] `just init-project` has been run and committed: `.agentic-template`, `template.just`, and `base-image/` no longer exist, and `README.md` describes this project.
- [ ] Human: `github.tier` and `github.merge_gate` in `.agenticwork.json` were chosen for this project before `just setup-github` ran.
- [ ] Human: `captain.allowed` in `.agenticwork.json` is `false` or missing, or Captain mode was allowed for this project on purpose.
- [ ] Human: `just setup-github` has been run on the host and the token it describes is in `.env`, or the project declares tier 0 and needs none.
- [ ] `.devcontainer/Dockerfile` installs the target project's language toolchain, pins a versioned base image tag, and rebuilds cleanly.
- [ ] `just check` runs real formatting, linting, type-checking, unit tests, and `taskmd validate`, exiting 0 on a clean repo.
- [ ] `.github/workflows/ci.yml` runs `just check` on pull requests and `main`.
- [ ] `.github/rulesets/main.json` requires the `project-checks` job by its exact name with `integration_id` 15368, and (human) `just setup-github` has been rerun on the host after the merge; or the plan has no rulesets.
- [ ] `.agenticwork.json` fits this project: the CI wait matches its CI, and `pr.gate_paths` names its manifests and linter configs instead of `base-image`.
- [ ] `AGENTS.md` Project Overview reflects the actual project name, purpose, and stack.
- [ ] `docs/architecture.md` captures the initial components, tech stack, and invariants.

## Verification

```bash
taskmd verify 001
```
