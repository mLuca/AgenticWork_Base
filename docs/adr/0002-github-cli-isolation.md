# ADR-0002: GitHub CLI (`gh`) Installation and Per-Project Credential Isolation

* **Status:** Accepted (`GH_TOKEN` guidance partially superseded by ADR-0005)
* **Date:** 2026-11-29

---

## Context

Projects created from `AgenticWork_Base` are hosted on GitHub. Agents running inside a DevContainer benefit from having the `gh` CLI available (to inspect failed CI runs, check PR status, or open draft PRs), while the developer also uses `gh` on the host to create repositories from this template and merge PRs.

However, a standard `gh auth login` OAuth token grants account-wide repository access. Sharing `~/.config/gh` across DevContainers via a named Docker volume (as done for `agy`, `claude`, and `codex`) would break project-to-project isolation by allowing an autonomous agent in Project A to modify Project B or `AgenticWork_Base`.

## Decision

1. **Install `gh` in `base-image/Dockerfile`** so every project container has the binary ready out of the box.
2. **Do NOT mount a shared `~/.config/gh` Docker volume** in `.devcontainer/devcontainer.json`.
3. **Keep account-wide `gh auth login` on the host machine only** (for creating repos from the template, managing branch rulesets, and merging PRs).
4. **Authenticate `gh` inside a container per project (opt-in only)** using a GitHub **Fine-Grained Personal Access Token** (`GH_TOKEN`) scoped strictly to that single repository (documented in `.env.example`, passed via a project-local gitignored `.env` file).
5. **Enforce defense-in-depth guardrails** in `AGENTS.md` and `.claude/settings.json` denying `gh pr merge` and `gh repo delete`, paired with GitHub branch protection on `main`.

## Alternatives Considered

1. **Sharing `~/.config/gh` in a named Docker volume across all DevContainers:** Rejected because an account-wide OAuth token violates our core project-to-project isolation guarantee.
2. **Omitting `gh` from the container entirely:** Rejected because having the binary pre-installed costs almost nothing and enables safe single-repo CI debugging and draft PR workflows whenever a Fine-Grained PAT is provided.

## Consequences

* **Positive:** Zero cross-project GitHub blast radius; agents can still inspect CI logs and open draft PRs on their own repo when opted in; merging to `main` remains a human gate.
* **Negative / Tradeoffs:** Enabling `gh` inside a specific project container requires creating a single-repo Fine-Grained PAT in GitHub and placing it in that project's local `.env`.
