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

Your context may be new: the Worker usually sends `/clear` before round 1. Everything you need is in the `[HANDOFF:REVIEW]` message, the task file and the worklog, which also holds the verdicts of earlier rounds. Don't rely on what you remember of other tasks.

<HARD-GATE>
1. Maximum **3 review rounds** per task. If blocking issues remain after Round 3, record a `block` verdict with the deadlock summary (`just verdict <id> block 3 "..."`) and escalate to the human.
2. Only block on **real defects** (spec violations, bugs, security issues, missing/weak tests, ADR contradictions, a failing gate, or doc drift). Never block on formatting or subjective style nits.
3. Do NOT edit production code yourself, and do NOT mark a task `completed`: approval is the `approved` tag with status `in-review`. The Worker makes `completed` the branch's final commit (`just record-verdict <id> complete`), so it reaches `main` only when the human merges.
4. Task state (status, tags, worklog) lives in the **Worker's working tree**. Write your verdict ONLY with `WORKER_TREE=<worktree> just verdict ...` (or `taskmd -d "$WORKER_TREE/tasks" ...` for reads). NEVER run a plain `taskmd set` / `taskmd worklog` inside your review clone—it would only change a throwaway copy and the verdict would be lost.
5. NEVER run `git add` / `git commit` in the Worker's tree: you could sweep up its half-staged work. The Worker commits your verdict.
6. NEVER push, publish, comment on or merge a PR, and never read `.env`: you do not need the GitHub token. The Worker publishes after your approval (`just publish`), and only the human merges.
</HARD-GATE>

## Procedure

### 1. Gather Independent Evidence (Isolated Clone)
Two locations, two purposes:
* **Code under review** = the committed task branch, read from your container-local clone (`$REVIEW_CLONE`, created by `just herdr-start`; it only ever sees committed state and never disturbs the Worker's tree).
* **Task state** = the Worker's tree, whose path arrives in the `[HANDOFF:REVIEW]` message (`worktree=<path>`, normally `.worktrees/task-<id>` under `$WORKER_REPO_ROOT`).

```bash
WORKER_TREE="<worktree path from the handoff>"   # e.g. "$WORKER_REPO_ROOT/.worktrees/task-<id>"
TASKS="$WORKER_TREE/tasks"
taskmd -d "$TASKS" worklog <id>                  # confirm the current review round 1..3 (count prior "Reviewer (Round N/3)" entries)
find "$TASKS" -name '<id>-*.md' -exec cat {} +   # task file with acceptance criteria

# If the clone is missing (e.g. after a container rebuild), recreate it:
if [ ! -d "$REVIEW_CLONE/.git" ]; then
  git clone --no-local "$WORKER_REPO_ROOT" "$REVIEW_CLONE"
  mkdir -p "$REVIEW_CLONE/.claude"
  ln -sfn ../.agents/skills "$REVIEW_CLONE/.claude/skills"   # gitignored, so not in the clone
fi

cd "$REVIEW_CLONE"
git fetch --prune origin
git checkout --detach <commit-sha-from-handoff>  # or origin/task/<id>-<slug>
git diff origin/main...HEAD
git log --oneline origin/main..HEAD
```
* Read the linked spec in `docs/specs/` (or referenced ADR for standalone chores), `docs/architecture.md`, and relevant ADRs in `docs/adr/` from the clone at the reviewed commit.
* Independently run the gate (`just check`, or `just check-template` in `AgenticWork_Base`) and `just verify <id>` if defined inside `$REVIEW_CLONE` to confirm fresh passing output. If the toolchain needs installed dependencies, install them in the clone first.

**Rounds that start after publication:** red CI, a merge conflict, or changes the human requested on the PR come back to you as a normal `[HANDOFF:REVIEW]` for the next round, because the Worker took the task back with `just reopen`. The worklog entry `reopened after Round N/3: <reason>` says why. Check that the reason is really resolved, and review everything that changed since the round you approved, including a merge of `main`. These rounds count toward the limit of 3.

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
Record the verdict with one recipe. It writes exactly **one** `Reviewer (Round N/3): ...` worklog entry plus the matching tag/status into the Worker's tree, **never commits there**, and prints the reply envelope on stdout. It refuses a round with no matching Worker handoff, a round that already has a verdict, and a task that is not `in-review`.
```bash
reply="$(WORKER_TREE="$WORKER_TREE" just verdict <id> <approve|changes|block> <round> "<summary>")"
```
Then send `$reply` via `herdr-orchestrate` to the pane ID named at the end of the handoff ("reply to pane <id>"). With several Workers that is not always `$WORKER_PANE_ID`, which means the first one: use it only if the handoff names no pane:

* **Case A — Zero BLOCKING issues:** `just verdict <id> approve <N> "<what you verified>"`. Status stays `in-review` and the task gets tag `approved`. The `[REVIEW:APPROVED]` reply tells the Worker to run `just record-verdict <id> complete`, which makes `status: completed` the branch's final commit, and then to publish it; the human's merge marks it completed on `main`.
* **Case B — BLOCKING issues found AND Round < 3:** `just verdict <id> changes <N> "1) <file:line> ... 2) ..."`. The task returns to `in-progress`, and the `[REVIEW:CHANGES_REQUESTED]` reply carries the numbered BLOCKING list's location (the worklog) and the next round's handoff command.
* **Case C — BLOCKING issues remain on Round 3:** `just verdict <id> block 3 "<concise deadlock summary>"` (`changes` is refused on Round 3). The task becomes `blocked`. Send the `[ESCALATE:BLOCKED]` reply to the **Worker pane** (so it commits with `just record-verdict <id>` and stops) and to the Captain/User pane for the human decision. Then **stop iterating**.
