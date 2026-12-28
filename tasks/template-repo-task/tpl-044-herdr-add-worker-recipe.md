---
id: "tpl-044"
title: "just herdr-add-worker starts another Worker pane for the running workspace"
status: pending
priority: medium
dependencies: ["tpl-036"]
touches:
  - "justfile"
  - "scripts/herdr-start.sh"
  - "tests/herdr-start.bats"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - ".agents/skills/review-task/SKILL.md"
  - "README.md"
tags: ["template-maintenance", "herdr"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats"
---

# `just herdr-add-worker`

## Reference

* `docs/adr/0006-task-state-and-merge-completion.md` (one Captain assigns tasks when several Workers run), `docs/adr/0010-vscode-credential-forwarding.md` (what every pane must be stripped of)
* `.agents/skills/herdr-orchestrate/SKILL.md`, "Panes for Several Workers": several Workers share one Reviewer, but `just herdr-start` creates only one Worker, so the second pane is set up by hand.

## Context & Scope

In scope:
* **`just herdr-add-worker [<cli>]`** adds one Worker pane to the workspace that `herdr-start` created. The CLI is resolved like `herdr-start`'s Worker after `tpl-036`: argument, `WORKER_AGENT`, config, built-in default. It works from any terminal in the container, so it finds the panes by label inside the workspace named after the project, not through the caller's environment.
* **Same guards as `herdr-start`:** container only, the credential self-test, the check of the running server's environment, and the same `unset` prefix before the CLI starts. Add this as a mode of `scripts/herdr-start.sh`, so the guards exist once.
* **The pane:** split from the `worker` pane, started in the main checkout, labeled `worker-<n>` with the lowest free number from 2. It gets the same variables as the other panes, but `WORKER_PANE_ID` is its own ID.
* **It stops without creating a pane** if no server runs, the project has no workspace or more than one, or the `worker` or `reviewer` label is missing or not unique. It also stops if no agent runs in the `reviewer` pane: Herdr restores a saved workspace with its panes and labels but not necessarily the agents. This happened while planning. The message then says to close the workspace and run `just herdr-start`. Check which `herdr` command shows a pane's agent reliably, for `claude`, `codex` and `agy`.
* **If a step after the split fails,** close the new pane again.
* **At the end it prints** the pane ID and a prompt to paste, which says that the Captain assigns the task ID and that this Worker doesn't run `just pick`.
* **`review-task` and `herdr-orchestrate`:** the Reviewer replies to the pane ID named in the handoff. `$WORKER_PANE_ID` is only for a handoff without one, because it always means the first Worker. `herdr-orchestrate` uses the recipe instead of the manual steps.
* **`README.md`:** the recipe, next to `just herdr-start`.

This sequence was tested while planning, with shells instead of agents, from a pane that `herdr-start` had created:

```bash
P2="$(herdr pane split "$WORKER_PANE_ID" --direction down --cwd "$WORKER_REPO_ROOT" --no-focus | jq -er '.result.pane.pane_id')"
herdr pane rename "$P2" worker-2
herdr pane run "$P2" "export WORKER_PANE_ID=$P2 REVIEWER_PANE_ID=$REVIEWER_PANE_ID WORKER_REPO_ROOT=$WORKER_REPO_ROOT REVIEW_CLONE=$REVIEW_CLONE && claude --dangerously-skip-permissions"
```

Out of scope:
* A second Reviewer, a Captain pane, assigning tasks automatically, and removing a Worker pane.
* A limit on Workers. `just pick` already stops at the limit for open PRs.

## Acceptance Criteria

* [ ] In the new pane, `WORKER_PANE_ID` is its own ID, and `REVIEWER_PANE_ID`, `MONITOR_PANE_ID`, `WORKER_REPO_ROOT` and `REVIEW_CLONE` match the first Worker's.
* [ ] A second call creates `worker-3`; if `worker-2` was closed, its number is used again.
* [ ] A test per reason to stop listed above shows that no pane was created. A failure after the split leaves no extra pane.
* [ ] A running server that carries a forwarding variable is refused, and the new pane unsets them before anything else runs.
* [ ] Labels in another project's workspace are ignored.
* [ ] `just herdr-start` behaves as before; its tests pass unchanged.
* [ ] `review-task` no longer offers `$WORKER_PANE_ID` as an equal alternative to the pane in the handoff.
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats`
* `just check-template`
* Once in the container: `just herdr-start`, `just herdr-add-worker`, and a handoff from `worker-2` that the Reviewer answers in the right pane. Log the result; if the Worker can't run this from its own pane, ask the human in the PR.
