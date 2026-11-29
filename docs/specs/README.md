# Feature Specifications (`docs/specs/`)

Feature specs define **what** we are building and **how we will verify it** *before* creating `taskmd` tasks or writing code.

## Lifecycle

1. Draft a spec using the `brainstorm-spec` skill from `0000-template.md` → `NNNN-<slug>.md`.
2. **Human Gate:** Review and approve the spec (and any related ADR in `docs/adr/`).
3. Decompose the approved spec into `tasks/` via the `plan-tasks` skill.
4. Reference the spec path inside every task file created from it.
