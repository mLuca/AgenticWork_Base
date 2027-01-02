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
2. Do NOT start implementing tasks until `taskmd validate` passes, the task breakdown is approved, and the `plan/<slug>` PR is merged. The human approves it. Only in Captain mode does the host Captain approve it instead (see below).
3. Only the **Captain**, here always the dispatcher role (the human, a dedicated captain pane, or a host Captain during its run), runs this skill and allocates task IDs (ADR-0006). Workers never create task files; they log `FOLLOW-UP:` entries instead.
4. Never commit to local `main`: task files and promotions go on a `plan/<slug>` branch, published with `just publish`. The human merges it, or a host Captain with `captain.sh merge`. A captain pane in the container never approves or merges.
</HARD-GATE>

**In Captain mode** (an assistant on the host, `AGENTS.md` §3; `captain` skill) these steps differ:
* **Scope:** plan only the work that the human named for the run: approved specs, or a fix or chore that needs no spec. An open question about a spec goes to the human.
* **Steps 1 and 6:** the branch is made in a linked worktree of the host Captain's own clone, pushed with the human's login (`captain` skill, "PRs That You Write"). Never use the shared checkout for it.
* **`just` and `taskmd`** may be missing on the host. `just active` runs through `captain.sh exec`. Without `taskmd`, take the next ID from `tasks/` on `origin/main` and the open `plan/*` PRs, and edit the files by hand. The Reviewer's gate and CI validate them.
* **Step 7:** instead of the human, another agent reviews the plan, and the host Captain approves the task list by merging the PR.

Small fixes that fit the **Fast Lane** (requested directly by the human, no spec, no ADR or `docs/architecture.md` impact, no new dependency, roughly under 30 minutes) need no task file: they go on a `fix/<slug>` branch in its own worktree, published with `just publish` (see `AGENTS.md` §3).

## Task Granularity Guidelines

* **1 task = 1 cohesive, testable unit of work** (typically 15–60 minutes of engineering work, small enough for one clean diff and focused review).
* Split backend/core logic, API/CLI wiring, and integration tests into clean sequential or parallel tasks when touching different modules.
* Do **not** create micro-tasks like "add import" or mega-tasks like "implement entire subsystem".

## Procedure

1. **Start from a fresh `main` on a plan branch:**
   * From the main checkout: `just sync-main`, then `git worktree add .worktrees/plan-<slug> -b plan/<slug> main` and work there. The main checkout stays on `main`, because it is also the human's working copy.
   * If `sync-main` exits 3 (private repository without a token), ask the human to run `git pull --ff-only` on the host first.
2. **Inspect existing backlog:**
   * Run `taskmd list` and `taskmd next-id` to see pending work and get the next available task ID. In-flight work is not on `main`: check `just active` so you do not plan over a task that is already being worked on.
   * Read the target spec in `docs/specs/` and `docs/architecture.md`.
3. **Design the task DAG:**
   * Decompose the spec into ordered tasks with explicit `dependencies` (IDs only).
   * Assign accurate `touches` paths (files or directories each task will edit) so `taskmd tracks` can compute conflict-free parallel tracks for Herdr workers.
   * **A new topic gets a test file of its own in `touches`,** not the biggest existing one. Many test runners run files in parallel, but not the tests within one, so a file that every task adds to ends up slowing down the whole suite.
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
     * **Verification:** exact targeted commands to run. Put into the `verify:` frontmatter block, which `just verify <id>` runs, **only checks that the gate doesn't cover** (`just check`, or `just check-template` in `AgenticWork_Base`), for example a live check. `just handoff` always runs the gate, so the block must list neither the gate nor a part of it, such as a linter or one of its test files: the Reviewer would repeat it. Such a command, useful to the Worker while it works, goes only into the text of this section. If the gate covers everything, leave the block out
   * Do **not** add a `## Worklog` section: with `worklogs: true` in `.taskmd.yaml`, `taskmd worklog` stores Worker and Reviewer entries in `tasks/.worklogs/<id>.md`. Commit that directory together with the task file.
   * If a task **replaces an existing PR** (for example a Dependabot PR), name that PR in the task body as `#<number>`: `just close-superseded <id> <pr>` closes only PRs the task file names.
   * If a task must **start from another branch than `main`** (for example a Dependabot branch), name it and give the exact command: `just start-task <id> origin/<branch>`.
   * Tasks a human performs alone (no Reviewer, e.g. building and tagging an image) carry the tag `human` from the start: CI exempts them from the `approved`-tag rule only if `human` was already on `main` before they are completed. `just pick` never hands them to an agent.
5. **Validate & inspect tracks:**
   * Run `taskmd validate` and fix any schema errors.
   * Run `taskmd graph --format ascii` and `taskmd tracks` (`just tracks-template` in `AgenticWork_Base`) to verify the dependency graph and identify safe parallel tracks.
6. **Commit and open the PR:**
   * Commit `tasks/` on `plan/<slug>`, then run `just publish` (no id) and `just pr-status` in the worktree. On `[CI:RED]` or `[PR:CONFLICT]`, fix it, commit and run both again; `just reopen` is only for tasks. Exit 3 means the human has to run the printed commands on the host.
   * Nothing is dispatched until the PR is merged. `just pick` and `just start-task` sync `main` afterwards, and `just cleanup-merged` removes the plan branch.
7. **Human Gate 1b** (in Captain mode it passes to the host Captain, see above)**:**
   * Present the task list, dependency graph, and `taskmd tracks` output to the human for approval before launching Worker agents.

## Promoting `FOLLOW-UP:` Entries

Workers log out-of-scope discoveries as `FOLLOW-UP: <description>` in their task worklogs. Periodically, and on a `plan/<slug>` branch:
1. Find unpromoted entries: `grep -rn "FOLLOW-UP:" tasks/ --include='*.md'`, minus those that already have a matching `PROMOTED:` line in the same worklog.
2. Create each new task with `taskmd next-id` as above.
3. Log the promotion in the **source** worklog so it is never promoted twice: `taskmd worklog <source-id> --add "PROMOTED: <description> -> <new-id>"`.
4. Commit and publish it like any other plan (step 6).
