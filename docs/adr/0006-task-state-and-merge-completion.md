# ADR-0006: Single-Dispatcher Task Assignment and Completion on Branch Merge

* **Status:** Accepted (amended by ADR-0012: Worker lifecycle after approval, task pick-up, post-merge cleanup; amended by ADR-0015: in Captain mode a host assistant approves the task list)
* **Date:** 2026-12-02
* **Supersedes (in part):** ADR-0003 §4 (marking `completed` on `main` after merge)

---

## Context

Storing `taskmd` status on each task branch while requiring the human to set `completed` *after* merging to `main` creates three problems, especially for parallel Worker–Reviewer pairs:

1. **Duplicate claims:** An `in-progress` claim written on branch `task/002-...` is invisible to a second Worker branching from `main`, so concurrent `taskmd next` calls can hand out the same task twice.
2. **Duplicate task IDs:** Parallel Workers running `taskmd next-id` on separate branches allocate colliding IDs when logging follow-up tasks.
3. **Post-merge friction:** Marking `completed` *after* merging to `main` requires either a direct push to `main` (contradicting the PR workflow) or a second PR per task, while dependent tasks stay blocked in the meantime. In Tier 0 (no container `GH_TOKEN`), failing to `git pull` on the host after each merge also leaves local `main` stale for subsequent branches and Reviewer diffs.

## Decision

1. **Never commit directly to local `main`:**
   * All changes—including task planning (`plan-tasks`), follow-up promotions, and ADR updates—go on a dedicated branch (e.g., `plan/<slug>` or `task/<id>-<slug>`) and land on `main` via PR.
   * Keeping local `main` clean guarantees the host's `git pull --ff-only` after each merge never diverges.
2. **Single dispatcher owns task assignment and new task IDs:**
   * Only the **Captain** (human or dedicated captain pane) runs `taskmd next` / `taskmd tracks` against an up-to-date `main` and assigns each Worker an explicit task ID.
   * Parallel Workers never self-claim via `taskmd next`. A single standalone Worker may run `taskmd next` only when reading from an up-to-date `main`.
   * Only the Captain creates new task files, committing them on a `plan/<slug>` branch merged via PR. Workers record out-of-scope discoveries as `FOLLOW-UP: <description>` entries in their task worklog; when the Captain promotes one into a new task, the Captain marks it promoted (e.g., logging `PROMOTED: <description> -> <new-id>` in the source worklog) so it is never promoted twice.
3. **Every task branch starts from an up-to-date `main`:**
   * After every merge on GitHub, the human runs `git pull --ff-only` on the host (required in Tier 0 because the container holds no remote pull credentials).
   * `work-task` checks `main` freshness before cutting a new task branch (and warns when remote fetch is unavailable in Tier 0).
4. **Completion lands in the task branch's final approved commit:**
   * During implementation and review, branch status follows `pending` → `in-progress` → `in-review` → tag `approved` (unchanged).
   * When `[REVIEW:APPROVED]` arrives, the Worker sets `status: completed` (keeping the `approved` tag as the review audit trail) and commits `tasks/` as the branch's final commit before human push/merge.
   * **Why ADR-0003's premature-unblock concern no longer applies:** Dependent tasks evaluate prerequisite status from `main` (and Captain dispatches from `main`). Because `status: completed` only exists on the unmerged task branch until the PR lands, dependents stay blocked until the exact moment the PR merges to `main`.
   * Merging the PR (merge, squash, or rebase) atomically marks the task `completed` on `main` with zero extra commits on `main`. Abandoned or rejected branches never mark `main` completed; if the human requests changes on the PR, the Worker sets the branch back to `in-progress`.
   * Add a cheap CI check that fails any PR setting a task to `status: completed` without the `approved` tag.
5. **Branch-derived active view (`just active`):**
   * Because `main` no longer holds `in-progress` / `in-review` state, a read-only `just active` recipe inspects local `task/*` branches via `git show` to display all active tasks and their branch statuses without maintaining a second ledger.
6. **Split deterministic handoff/verdict helpers:**
   * Provide `just handoff` (Worker sets `in-review`, logs handoff, commits `tasks/`, prints handoff envelope).
   * Provide `just verdict` for the Reviewer that **only writes** task state (`taskmd -d "$WORKER_TREE/tasks"`) and prints the verdict envelope—it **never runs `git commit`** in the Worker's tree, so it cannot sweep up half-staged Worker changes.
   * Provide a separate Worker commit helper (e.g., `just record-verdict <id>`) that the Worker runs to commit `tasks/` (and set `completed` on approval).
7. **Fast Lane for small standalone fixes:**
   * **Eligible:** a fix or chore that the human requests directly, with no spec, no ADR or `docs/architecture.md` impact, no new dependency, and one small, focused diff (roughly under 30 minutes of work). Anything else, or anything the Reviewer judges larger than it looks, goes through the full flow.
   * **No task file:** the change goes on a `fix/<slug>` branch and its PR references the request (an issue, an ADR, or the human's instruction). With no task state, there is nothing to claim, complete, or promote, so the rules in Decisions 2–4 do not apply.
   * **Still required:** a failing test first where behavior changes, a fresh passing `just check` (`just check-template` in `AgenticWork_Base`), and **one** review round, by the Reviewer pane or by the human on the PR. If that round finds blocking issues, the change moves to the full flow with a task file instead of iterating in the Fast Lane.
   * The human merge gate and "never commit to local `main`" (Decision 1) apply unchanged.

## Alternatives Considered

1. **External / separate coordination-branch task ledger:** Rejected because `taskmd` stores status in each task file's YAML frontmatter; maintaining a separate ledger requires custom sync tooling and removes status transitions from PR diffs.
2. **Keep post-merge `completed` commits on `main`:** Rejected because it forces either direct pushes to `main` or an extra PR per task and leaves duplicate-claim/ID races unresolved.
3. **Allow Captain to commit `tasks/` directly to `main`:** Rejected because local commits on `main` reintroduce direct pushes to `main` and break `git pull --ff-only` on the host.

## Consequences

* **Positive:** Atomic task completion on merge (zero extra commits on `main`); eliminates parallel claim and task-ID races; CI enforces that `completed` requires `approved`; Reviewer never touches Worker git index/commits; live visibility preserved via `just active`; small fixes get a defined Fast Lane instead of bypassing the process.
* **Negative / Tradeoffs:** `main` only reflects `pending` and `completed` states (in-flight status requires `just active`); task planning and follow-up promotion go through a `plan/<slug>` PR; parallel Workers depend on the Captain to assign IDs and promote `FOLLOW-UP:` items.
