---
name: brainstorm-spec
description: >-
  Use when designing a new feature, significant change, or architectural update
  before planning tasks or writing code. Composes with Superpowers brainstorming
  to store agreed designs in docs/specs/ and check docs/adr/ for architectural impact.
---

# Brainstorm & Write Feature Spec

Use this skill before creating tasks or modifying code for any non-trivial feature or refactor.

<HARD-GATE>
Do NOT create `tasks/` files or write implementation code until the human has explicitly approved the resulting spec in `docs/specs/` (and any new ADR in `docs/adr/`).
</HARD-GATE>

## Procedure

1. **Load existing context first:**
   * Read `docs/architecture.md`.
   * Scan `docs/adr/` filenames (and read any ADRs relevant to the domain) so you do not violate accepted architectural tradeoffs.
   * Check `docs/specs/` for related or overlapping specs.
2. **Run Socratic design (compose with Superpowers `brainstorming`):**
   * Ask concise, targeted questions to clarify goals, non-goals, constraints, failure modes, and edge cases.
   * Surface at least two viable design options when non-obvious tradeoffs exist, with a clear recommendation.
3. **Write the spec:**
   * First make sure you are on a `plan/<slug>` branch, never on `main` (`git branch --show-current`). If not, run from the main checkout: `just sync-main`, then `git worktree add .worktrees/plan-<slug> -b plan/<slug> main`, and write the spec and any ADR in that worktree.
   * Copy `docs/specs/0000-template.md` to `docs/specs/NNNN-<slug>.md` (next sequential 4-digit number).
   * Fill in every section cleanly: Problem, Goals, Non-Goals, Proposed Design, Edge Cases, Architecture/ADR Impact, Acceptance Criteria, and Verification Plan.
4. **Check ADR impact:**
   * If the spec introduces a new dependency, storage model, API boundary, concurrency pattern, or reverses a prior decision, draft a matching ADR in `docs/adr/NNNN-<slug>.md` from `docs/adr/0000-template.md` with status `Proposed`.
   * Once approved, mark the ADR `Accepted` and note any required updates to `docs/architecture.md`.
5. **Human Gate 1:**
   * Present a short summary of the spec (and any drafted ADR) with clickable file paths and ask for explicit approval.
   * After approval, proceed to the `plan-tasks` skill.
