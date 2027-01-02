# Architecture Decision Records (ADRs)

ADRs capture **why** significant technical and architectural choices were made. They are **append-only**: never edit an accepted ADR to rewrite history—create a new ADR that supersedes it.

## When to Write an ADR

Create an ADR (using `0000-template.md`) whenever you:
* Choose or replace a major framework, language, database, or infrastructure dependency
* Define a cross-cutting pattern (auth, error handling, state management, concurrency, IPC)
* Make a deliberate tradeoff that a future agent might otherwise "helpfully" refactor away

## Naming & Status Lifecycle

* Filename: `NNNN-kebab-case-title.md` (e.g., `0002-use-sqlite-for-local-cache.md`)
* Statuses: `Proposed` → `Accepted` → `Deprecated` | `Superseded by NNNN`

## Index

* [0001-agentic-development-workflow.md](./0001-agentic-development-workflow.md) — Accepted (partially superseded by ADR-0003 and ADR-0004)
* [0002-github-cli-isolation.md](./0002-github-cli-isolation.md) — Accepted (`GH_TOKEN` guidance partially superseded by ADR-0005)
* [0003-strict-isolation-and-hardening.md](./0003-strict-isolation-and-hardening.md) — Accepted (partially superseded by ADR-0004, ADR-0005, and ADR-0006)
* [0004-reviewer-clone-env-hooks-versioned-image.md](./0004-reviewer-clone-env-hooks-versioned-image.md) — Accepted (hard-boundary wording clarified by ADR-0005; §2 hook wiring superseded by ADR-0009)
* [0005-github-token-tiers-and-pin-automation.md](./0005-github-token-tiers-and-pin-automation.md) — Accepted (Tier 0 wording partially superseded by ADR-0010; Tier 2 amended by ADR-0012)
* [0006-task-state-and-merge-completion.md](./0006-task-state-and-merge-completion.md) — Accepted (lifecycle after approval, pick-up and cleanup amended by ADR-0012)
* [0007-template-project-split-and-init.md](./0007-template-project-split-and-init.md) — Accepted
* [0008-outbound-network-egress-and-mitigations.md](./0008-outbound-network-egress-and-mitigations.md) — Accepted (threat model partially superseded by ADR-0010)
* [0009-system-gitconfig-scoped-hooks.md](./0009-system-gitconfig-scoped-hooks.md) — Accepted (supersedes ADR-0004 §2 in part)
* [0010-vscode-credential-forwarding.md](./0010-vscode-credential-forwarding.md) — Accepted (amends ADR-0005 Tier 0 and the ADR-0008 threat model)
* [0011-persistent-git-identity-volume.md](./0011-persistent-git-identity-volume.md) — Accepted (per-project git identity volume; recipes check the identity before changing task state)
* [0012-agent-published-draft-prs.md](./0012-agent-published-draft-prs.md) — Accepted (agents publish draft PRs under verified Tier 2 and clean up after merge; amends ADR-0005 and ADR-0006)
* [0013-agent-agnostic-guards.md](./0013-agent-agnostic-guards.md) — Accepted, Phases 1 and 2 implemented, Phase 3 not implemented yet (one deny list rendered per CLI; agents get their own GitHub identity and `main` requires the human's approval, per project since ADR-0014; token broker designed, built when triggered; amends ADR-0005, ADR-0012 and spec 0001 D1)
* [0014-project-configuration.md](./0014-project-configuration.md) — Accepted, steps 1 and 2 implemented, step 3 not implemented yet (`.agenticwork.json` holds workflow defaults; tier and merge gate only as a ceiling over GitHub; `approval`, `human` or `agent` merge gate per project; amends ADR-0005, ADR-0012 Decision 8 and ADR-0013 Decision 2)
* [0015-host-assistant-modes.md](./0015-host-assistant-modes.md) — Accepted, implemented (a host assistant is a Buddy by default and never merges; Captain mode, only when the human asks and the project allows it, implements approved specs and merges through `scripts/captain.sh`; amends ADR-0006, ADR-0012 Decision 8, ADR-0013 Decision 2 and ADR-0014; scope and limits amended by ADR-0016)
* [0016-scope-of-a-captain-run.md](./0016-scope-of-a-captain-run.md) — Accepted (the human's request defines a Captain run: specs, tasks or other named work; red lines hold even if the human asks; amends ADR-0015 Decisions 1 to 3)
