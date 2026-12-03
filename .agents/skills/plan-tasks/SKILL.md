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
1. Never plan tasks without an approved spec (or an explicit human request for a standalone fix/chore too large for the Fast Lane).
2. Do NOT start implementing tasks until `taskmd validate` passes, the human approves the task breakdown, and the `plan/<slug>` PR is merged.
3. Only the **Captain** (the human or a dedicated captain pane) runs this skill and allocates task IDs (ADR-0006). Workers never create task files; they log `FOLLOW-UP:` entries instead.
4. Never commit to local `main`: task files and promotions go on a `plan/<slug>` branch and land via PR.
</HARD-GATE>

Small fixes that fit the **Fast Lane** (requested directly by the human, no spec, no ADR or `docs/architecture.md` impact, no new dependency, roughly under 30 minutes) need no task file: they go on a `fix/<slug>` branch (see `AGENTS.md` §3).

## Task Granularity Guidelines

* **1 task = 1 cohesive, testable unit of work** (typically 15–60 minutes of engineering work, small enough for one clean diff and focused review).
* Split backend/core logic, API/CLI wiring, and integration tests into clean sequential or parallel tasks when touching different modules.
* Do **not** create micro-tasks like "add import" or mega-tasks like "implement entire subsystem".

## Procedure

1. **Start from a fresh `main` on a plan branch:**
   * Confirm local `main` matches `origin/main` (the human runs `git pull --ff-only` on the host after each merge), then `git switch -c plan/<slug> main`.
2. **Inspect existing backlog:**
   * Run `taskmd list` and `taskmd next-id` to see pending work and get the next available task ID. In-flight work is not on `main`: check `just active` so you do not plan over a task that is already being worked on.
   * Read the target spec in `docs/specs/` and `docs/architecture.md`.
3. **Design the task DAG:**
   * Decompose the spec into ordered tasks with explicit `dependencies` (IDs only).
   * Assign accurate `touches` paths (files or directories each task will edit) so `taskmd tracks` can compute conflict-free parallel tracks for Herdr workers.
   * Include a final documentation/cleanup check if `docs/architecture.md` or an ADR must be updated.
4. **Create task files in `tasks/`:**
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
     * **Verification:** exact commands to run (`just check`, or `just check-template` in `AgenticWork_Base`, + any targeted test command), ideally mirrored in a `verify:` frontmatter block so `taskmd verify <id>` can run them
   * Do **not** add a `## Worklog` section: with `worklogs: true` in `.taskmd.yaml`, `taskmd worklog` stores Worker and Reviewer entries in `tasks/.worklogs/<id>.md`. Commit that directory together with the task file.
   * Tasks a human performs alone (no Reviewer, e.g. building and tagging an image) carry the tag `human` from the start: CI exempts them from the `approved`-tag rule only if `human` was already on `main` before they are completed.
5. **Validate & inspect tracks:**
   * Run `taskmd validate` and fix any schema errors.
   * Run `taskmd graph --format ascii` and `taskmd tracks` (`just tracks-template` in `AgenticWork_Base`) to verify the dependency graph and identify safe parallel tracks.
6. **Commit and open the PR:**
   * Commit `tasks/` on `plan/<slug>` and push it for a PR. Nothing is dispatched until the human merges it and pulls `main` (`git pull --ff-only`).
7. **Human Gate 1b:**
   * Present the task list, dependency graph, and `taskmd tracks` output to the human for approval before launching Worker agents.

## Promoting `FOLLOW-UP:` Entries

Workers log out-of-scope discoveries as `FOLLOW-UP: <description>` in their task worklogs. Periodically, and on a `plan/<slug>` branch:
1. Find unpromoted entries: `grep -rn "FOLLOW-UP:" tasks/ --include='*.md'`, minus those that already have a matching `PROMOTED:` line in the same worklog.
2. Create each new task with `taskmd next-id` as above.
3. Log the promotion in the **source** worklog so it is never promoted twice: `taskmd worklog <source-id> --add "PROMOTED: <description> -> <new-id>"`.
4. Commit and merge via PR like any other plan.
