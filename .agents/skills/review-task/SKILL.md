---
name: review-task
description: >-
  Use when acting as an independent Reviewer agent inspecting a task in
  in-review status. Runs a two-stage review (spec compliance, then architecture
  and quality) with a strict 3-round circuit breaker. Replaces Superpowers
  requesting-code-review for this repository.
---

# Independent Code Review (Reviewer Role)

Use this skill when reviewing a completed task branch handed off by a Worker agent. Operate with **fresh, skeptical eyes**—never assume the Worker's summary is accurate without checking the actual diff and running verification yourself.

<HARD-GATE>
1. Maximum **3 review rounds** per task. If blocking issues remain after Round 3, mark the task `blocked`, document the deadlock in `## Worklog`, and escalate to the human.
2. Only block on **real defects** (spec violations, bugs, security issues, missing/weak tests, ADR contradictions, failing `just check`, or doc drift). Never block on formatting or subjective style nits.
3. Do NOT edit production code yourself, and do NOT mark a task `completed`—keep status `in-review` with tag `approved` so dependent tasks remain blocked until the human merges to `main`.
</HARD-GATE>

## Procedure

### 1. Gather Independent Evidence (Isolated Worktree)
* Read the task file in `tasks/` (including `## Worklog` to confirm the current review round `1..3`).
* Read the linked spec in `docs/specs/` (or referenced ADR for standalone chores), `docs/architecture.md`, and relevant ADRs in `docs/adr/`.
* Inspect the task branch from the Reviewer's isolated `.worktrees/reviewer` checkout (set up by `just herdr-start`) so you never disturb the Worker's working tree:
  ```bash
  git fetch --all --prune 2>/dev/null || true
  git checkout --detach <task-branch>
  git diff main...<task-branch>
  git log --oneline main..<task-branch>
  ```
* Independently run `just check` (and `taskmd verify <id>` if defined) inside the Reviewer worktree to confirm fresh passing output.

### 2. Stage 1 — Spec & Acceptance Criteria Compliance
Check every item strictly:
* Does the implementation satisfy **every** Acceptance Criterion in the task file and its parent spec?
* Did the Worker stay within scope (no unrelated refactors or unrequested behavior changes)?
* Are edge cases and error paths from the spec handled?

If Stage 1 has major gaps, list them clearly and still complete a quick pass of Stage 2 so the Worker gets comprehensive feedback in one round.

### 3. Stage 2 — Architecture, Tests, and Quality
* **Architecture & ADRs:** Does the change respect `docs/architecture.md` invariants and accepted ADRs in `docs/adr/`?
* **Test Rigor:** Do tests verify real behavior and edge cases (not just tautological mocks or happy-path smoke checks)?
* **Correctness & Safety:** Any race conditions, resource leaks, error-swallowing, or security flaws?
* **Documentation Sync:** If structure, public interfaces, or invariants changed, was `docs/architecture.md` (and/or an ADR) updated?

### 4. Classify Findings Strictly
Separate every comment into exactly two buckets:
* **BLOCKING:** Must be fixed before approval (cite exact `file:line`, what is wrong, and what acceptance criterion/invariant it violates).
* **NON-BLOCKING (Optional):** Minor improvements the Worker may ignore without blocking approval.

### 5. Record Verdict & Notify via Herdr
Record your verdict via `taskmd worklog <id> --add "Reviewer (Round N/3): ..."` (or directly under `## Worklog` for multi-line blocking lists), then act:

* **Case A — Zero BLOCKING issues:**
  * Keep status `in-review` (do **not** set `completed` before human merge) and tag the task as approved:
    ```bash
    taskmd set <id> --add-tag approved
    ```
  * Send `[REVIEW:APPROVED]` to the sender pane (or `$WORKER_PANE_ID` / pane labeled `worker` in `herdr pane list`) via `herdr-orchestrate`.
  * The human sets `taskmd set <id> --status completed` once the branch is merged to `main`.
* **Case B — BLOCKING issues found AND Round < 3:**
  * Keep status `in-review` (or return to `in-progress` with `taskmd set <id> --status in-progress`).
  * Send `[REVIEW:CHANGES_REQUESTED]` with the numbered BLOCKING list to the sender pane (or `$WORKER_PANE_ID` / pane labeled `worker`) via `herdr-orchestrate`.
* **Case C — BLOCKING issues remain on Round 3:**
  * Run `taskmd set <id> --status blocked`.
  * Log a concise summary of the unresolved disagreement/failure via `taskmd worklog <id> --add "..."`.
  * Send `[ESCALATE:BLOCKED]` to the Captain/User pane and **stop iterating**.
