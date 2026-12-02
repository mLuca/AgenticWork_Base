# Project Agent Instructions (`AGENTS.md`)

This file is the single source of truth for **all** coding agents (`agy`, `claude`, `codex`, and any other agent) working in this repository. Keep it concise; put multi-step procedures in `.agents/skills/` and architectural truth in `docs/`.

---

## 1. Project Overview

> **Template placeholder:** Replace this section when starting a new project (see `tasks/001-configure-project-toolchain.md`).

* **Purpose:** `<Short 1–2 sentence description of this project>`
* **Primary Stack:** `<e.g., TypeScript / Python / Rust / Go>`
* **Deterministic Verification Gate:** `just check` (MUST pass before any task moves to `in-review` or `completed`)

---

## 2. Repository Map & Sources of Truth

| Path | Role | Update Cadence |
| :--- | :--- | :--- |
| `docs/architecture.md` | Living current truth of components, data flow, and invariants | Whenever structure or invariants change |
| `docs/adr/` | Append-only Architecture Decision Records (*why* decisions were made) | Whenever a significant technical choice is made or reversed |
| `docs/specs/` | Feature design specs (goals, non-goals, edge cases, acceptance criteria) | Before planning tasks for a feature |
| `tasks/` | Git-tracked `driangle/taskmd` task files (one Markdown file per task) | Continuously during planning, work, and review |
| `.agents/skills/` | Repo workflow skills (`taskmd`, Herdr orchestration, review loop) | When improving the workflow or adding domain runbooks |
| `justfile` | Standard build, lint, typecheck, test, and workflow commands | When adding project checks or scripts |

**Rule:** Never contradict an accepted ADR in `docs/adr/` without proposing a superseding ADR first.

---

## 3. End-to-End Workflow

All non-trivial work follows a four-stage lifecycle with explicit human gates:

1. **Design (`brainstorm-spec` + Superpowers `brainstorming`)**
   * Clarify intent, edge cases, and non-goals before writing code.
   * Write the agreed spec to `docs/specs/NNNN-<slug>.md` (and draft an ADR in `docs/adr/` if architectural).
   * **Human Gate:** Wait for human approval of the spec before creating tasks.
2. **Plan (`plan-tasks`)**
   * Decompose the approved spec into atomic `taskmd` files in `tasks/`.
   * Populate `dependencies` and `touches` accurately so `taskmd tracks` can compute conflict-free parallel tracks.
   * **Human Gate:** Wait for human approval of the task list before autonomous execution.
3. **Execute ↔ Review Loop (`work-task`, `review-task`, `herdr-orchestrate`)**
   * **Worker** (`worker` pane) claims a `pending` unblocked task, sets status to `in-progress`, implements with strict TDD, passes `just check`, then sets status to `in-review`, logs the handoff, **commits `tasks/` (including `tasks/.worklogs/`)**, and notifies the **Reviewer** (`reviewer` pane, `$REVIEWER_PANE_ID`) via Herdr.
   * **Reviewer** operates in a fresh context from its own container-local clone (`$REVIEW_CLONE`, committed state only; ideally a different model/CLI), verifies spec compliance, architecture/ADR alignment, test quality, and doc updates, and replies to `$WORKER_PANE_ID`. Task state lives in the Worker's tree, so the Reviewer always reads and writes it with `taskmd -d "<worker-tree>/tasks" ...` and the Worker commits each verdict. On approval, the Reviewer keeps status `in-review` and adds the `approved` tag (`taskmd -d "<worker-tree>/tasks" set <id> --add-tag approved`)—never `completed`—so dependent tasks stay blocked until merge.
   * **Circuit Breaker:** Maximum **3 review rounds** per task. If still unresolved after Round 3, set status to `blocked`, log the exact deadlock in the task worklog, and escalate to the human.
4. **Merge (Human Gate)**
   * Once approved (`in-review` + tag `approved`), the human reviews and merges the branch to `main`, then marks the task `completed` (`taskmd set <id> --status completed`).

---

## 4. Skills Architecture

Two skill tiers are active inside the devcontainer:

* **Global curated `obra/superpowers` skills** (installed in the container image):
  * `using-superpowers`, `brainstorming`, `test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`, `finishing-a-development-branch`, `writing-skills`
  * Use these for engineering craft, debugging, TDD, and verification discipline.
* **Repo workflow skills** (`.agents/skills/` — take precedence over global skills):
  * `brainstorm-spec` — saves specs to `docs/specs/` and checks `docs/adr/`
  * `plan-tasks` — turns specs into `driangle/taskmd` files (replaces Superpowers planning)
  * `work-task` — executes a `taskmd` task through `just check` and Herdr handoff
  * `review-task` — fresh-context Reviewer rubric + 3-round circuit breaker
  * `herdr-orchestrate` — Herdr pane coordination & parallel worktree execution

Do **not** create `docs/plans/` checklists or use internal subagent loops when the repo workflow expects `taskmd` files and Herdr panes.

---

## 5. `taskmd` Conventions (`driangle/taskmd`)

Common commands:
* `taskmd next` — pick the highest-priority unblocked `pending` task
* `taskmd next-id` — get the next available task ID when planning
* `taskmd list` / `taskmd list --status in-review` / `taskmd status` — inspect queue & active tasks
* `taskmd tracks` — identify conflict-free parallel tracks based on `dependencies` & `touches`
* `taskmd set <id> --status <status>` — update lifecycle state (`pending` → `in-progress` → `in-review` → `completed` | `blocked`)
* `taskmd worklog <id> --add "<note>"` — append a timestamped entry to a task's worklog (stored in `tasks/.worklogs/<id>.md`; commit it together with the task file)
* `taskmd -d <worker-tree>/tasks <command>` — operate on another checkout's task files (the Reviewer uses this for every status/tag/worklog change)
* `taskmd verify <id>` — run task-level `verify:` checks (in addition to `just check`)
* `taskmd validate` — validate all task frontmatter

Every feature task must link to its parent spec (`docs/specs/...`); small standalone chores or bug fixes may reference an ADR or issue context directly. Every task file must list accurate `touches:` paths, define testable Acceptance Criteria, and specify concrete Verification commands (ideally in a `verify:` frontmatter block).

---

## 6. Hard Guardrails

* **Never push directly to `main`** and never force-push shared branches. The tracked `.githooks/pre-push` guard (activated inside the devcontainer for repos under `/workspaces/` and `/tmp/herdr-review/` by `includeIf` rules in the base image's `/etc/gitconfig`, see ADR-0009) is a soft local check for all CLIs. The hard boundary is credentials: the container holds no `Contents: write` token unless `main` has server-side protection (see ADR-0005).
* **Never merge PRs or delete repos** via `gh` — opening draft PRs and inspecting CI runs is fine only with a repo-scoped `GH_TOKEN` of the appropriate tier (`.env.example`), while merging to `main` is always a human gate.
* **Never claim a task is done or ready for review** without freshly running `just check` and observing exit code 0 in the current session.
* **Never bypass or weaken tests/linters** to make a check pass.
* **Never commit secrets**, `.env` files, or credentials.
* **Keep docs in sync:** Structural changes require updating `docs/architecture.md` (and adding an ADR when a durable tradeoff is chosen).
* **Stay scoped:** Only edit files relevant to your claimed task; log unrelated issues as new `pending` tasks in `tasks/` instead of expanding scope silently.
