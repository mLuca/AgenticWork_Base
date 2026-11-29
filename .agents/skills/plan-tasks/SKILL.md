---
name: plan-tasks
description: >-
  Use when breaking an approved feature spec in docs/specs/ into actionable,
  dependency-tracked driangle/taskmd files in tasks/. Replaces Superpowers
  writing-plans for this repository.
---

# Plan Tasks with `taskmd`

Turn an approved spec (`docs/specs/NNNN-<slug>.md`) into atomic, testable Markdown tasks managed by `driangle/taskmd`.

<HARD-GATE>
1. Never plan tasks without an approved spec (or an explicit human request for a small standalone fix/chore).
2. Do NOT start implementing tasks until `taskmd validate` passes and the human approves the task breakdown.
</HARD-GATE>

## Task Granularity Guidelines

* **1 task = 1 cohesive, testable unit of work** (typically 15–60 minutes of engineering work, small enough for one clean diff and focused review).
* Split backend/core logic, API/CLI wiring, and integration tests into clean sequential or parallel tasks when touching different modules.
* Do **not** create micro-tasks like "add import" or mega-tasks like "implement entire subsystem".

## Procedure

1. **Inspect existing backlog:**
   * Run `taskmd list` and `taskmd next-id` to see active/pending work and get the next available task ID.
   * Read the target spec in `docs/specs/` and `docs/architecture.md`.
2. **Design the task DAG:**
   * Decompose the spec into ordered tasks with explicit `dependencies` (IDs only).
   * Assign accurate `touches` paths (files or directories each task will edit) so `taskmd tracks` can compute conflict-free parallel tracks for Herdr workers.
   * Include a final documentation/cleanup check if `docs/architecture.md` or an ADR must be updated.
3. **Create task files in `tasks/`:**
   * Name files `NNN-<kebab-slug>.md` (e.g., `002-add-token-parser.md`).
   * Use valid YAML frontmatter:
     ```yaml
     ---
     id: "002"
     title: "Add token parser"
     status: pending
     priority: high
     dependencies: ["001"]
     touches: ["src/parser/", "tests/parser/"]
     tags: ["feature-slug"]
     ---
     ```
   * Every task body MUST include:
     * **Spec Reference:** link to `docs/specs/NNNN-<slug>.md` (and relevant ADRs). For a standalone chore or fix approved without a spec, use a `## Reference` section pointing to the ADR or issue instead.
     * **Context & Scope:** what is in scope and explicitly out of scope
     * **Acceptance Criteria:** concrete, testable checkboxes
     * **Verification:** exact commands to run (`just check` + any targeted test command), ideally mirrored in a `verify:` frontmatter block so `taskmd verify <id>` can run them
   * Do **not** add a `## Worklog` section: with `worklogs: true` in `.taskmd.yaml`, `taskmd worklog` stores Worker and Reviewer entries in `tasks/.worklogs/<id>.md`. Commit that directory together with the task file.
4. **Validate & inspect tracks:**
   * Run `taskmd validate` and fix any schema errors.
   * Run `taskmd graph --format ascii` and `taskmd tracks` to verify the dependency graph and identify safe parallel tracks.
5. **Human Gate 1b:**
   * Present the task list, dependency graph, and `taskmd tracks` output to the human for approval before launching Worker agents.
