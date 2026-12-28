---
id: "tpl-044"
title: "just herdr-add-worker starts another Worker pane for the running workspace"
status: completed
priority: medium
dependencies: ["tpl-036", "tpl-046"]
touches:
  - "justfile"
  - "scripts/herdr-start.sh"
  - "tests/herdr-start.bats"
  - ".agents/skills/herdr-orchestrate/SKILL.md"
  - ".agents/skills/review-task/SKILL.md"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "herdr", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats"
completed_at: 2026-12-28
---

# `just herdr-add-worker`

## Reference

* `docs/adr/0006-task-state-and-merge-completion.md` (one Captain assigns tasks when several Workers run), `docs/adr/0010-vscode-credential-forwarding.md` (what every pane must be stripped of)
* `.agents/skills/herdr-orchestrate/SKILL.md`, "Panes for Several Workers": several Workers share one Reviewer, but `just herdr-start` creates only one Worker, so the second pane is set up by hand.

## Context & Scope

In scope:
* **`just herdr-add-worker [<cli>]`** adds one Worker pane to the workspace that `herdr-start` created. The CLI is resolved like `herdr-start`'s Worker after `tpl-036`: argument, `WORKER_AGENT`, config, built-in default. Pass it as a script argument: setting `WORKER_AGENT` in the recipe would hide an exported one. `REVIEWER_AGENT` isn't read in this mode.
* **From any terminal in the container:** it finds the panes by label inside the workspace named after the project, not through the caller's environment. The project is the main checkout, resolved through `git rev-parse --git-common-dir` like `agh_main_root` in `scripts/agent-github.sh`. Today `REPO_ROOT` is the folder the script lies in, which inside a worktree is `.worktrees/task-<id>`. Use this for both modes. Run it as `git -C <folder of the script>/.. rev-parse --path-format=absolute --git-common-dir`: `tests/herdr-start.bats` calls the script from outside any repository, and without `--path-format` the answer is relative to that folder (`.git`). Outside a git checkout, keep the script's folder as today.
* **Same guards as `herdr-start`:** container only, the credential self-test, the check of the running server's environment, and the same `unset` prefix before the CLI starts. Add this as a mode of `scripts/herdr-start.sh`, so the guards exist once. This mode doesn't create or fetch the Reviewer's clone: the Reviewer may be in the middle of a review there.
* **The pane:** split from the `worker` pane with `--direction down`, started in the main checkout, labeled `worker-<n>` with the lowest free number from 2. It gets the same variables as the other panes, but `WORKER_PANE_ID` is its own ID. Resolve them all before the split. `REVIEW_CLONE` is the `cwd` of the `reviewer` pane in `herdr pane list`, because `herdr-start` may have used another path than the default. `MONITOR_PANE_ID` is empty if the human closed that pane.
* **It stops without creating a pane** if no server runs, the project has no workspace or more than one, or the `worker` or `reviewer` label is missing or not unique. It also stops if no agent runs in the `reviewer` pane, because Herdr restores a saved workspace with its panes and labels but without the agents. Tested with Claude: `.agent` in `herdr pane list` names the CLI about a second after `herdr-start` and is missing after a restore. Check it for `codex` and `agy` too. Retry for a few seconds before stopping. The message says to wait a moment if `herdr-start` just ran, and otherwise to close the workspace and run `just herdr-start`.
* **If a step after the split fails,** close the new pane again.
* **At the end it prints** the pane ID and a prompt to paste, which says that the Captain assigns the task ID and that this Worker doesn't run `just pick`.
* **`review-task` and `herdr-orchestrate`:** the Reviewer replies to the pane ID named in the handoff. `$WORKER_PANE_ID` is only for a handoff without one, because it always means the first Worker. The reply example in `herdr-orchestrate` hardcodes `$WORKER_PANE_ID` and doesn't run `herdr agent wait` first; fix both. `herdr-orchestrate` also uses the recipe instead of the manual steps.
* **`README.md` and `explainer/index.html`:** the recipe, next to `just herdr-start`.
* **One test against the real `herdr`,** skipped where it isn't installed. It starts the workspace with `shell` panes and checks the JSON paths this mode reads: labels, `workspace_id`, `cwd` and the split. `base-image.yml` already runs `check-template` inside the image, so this covers a changed `herdr` without a workflow change. Isolate it from the live server, or its teardown stops the Worker's and the Reviewer's own panes: unset every `HERDR_*` variable (in a Herdr pane, `HERDR_SOCKET_PATH` overrides everything else), and use temporary folders for `HOME`, `XDG_CONFIG_HOME`, `XDG_STATE_HOME` and `XDG_RUNTIME_DIR`. Before it starts its server, `herdr workspace list` must fail; if it doesn't, the test fails and neither starts nor stops a server. Acquire `tpl-046`'s lock helper (and close the lock FD in the test server process) so it cannot collide with a concurrent `bats` run.

This sequence was tested while planning, with shells instead of agents, from a pane that `herdr-start` had created:

```bash
P2="$(herdr pane split "$WORKER_PANE_ID" --direction down --cwd "$WORKER_REPO_ROOT" --no-focus | jq -er '.result.pane.pane_id')"
herdr pane rename "$P2" worker-2
herdr pane run "$P2" "export WORKER_PANE_ID=$P2 REVIEWER_PANE_ID=$REVIEWER_PANE_ID WORKER_REPO_ROOT=$WORKER_REPO_ROOT REVIEW_CLONE=$REVIEW_CLONE && claude --dangerously-skip-permissions"
```

Out of scope:
* A second Reviewer, a Captain pane, assigning tasks automatically, and removing a Worker pane.
* A limit on Workers. The Captain's `just pick` already stops at the limit for open PRs.
* The live run with real agents: `tpl-045`. Don't try it from a Worker pane, which belongs to the live workspace.

## Acceptance Criteria

* [ ] It works from a task worktree and finds the main checkout's workspace.
* [ ] It runs no git command in the Reviewer's clone.
* [ ] An exported `WORKER_AGENT` is used when the recipe gets no argument.
* [ ] In the new pane, `WORKER_PANE_ID` is its own ID, and `REVIEWER_PANE_ID`, `MONITOR_PANE_ID`, `WORKER_REPO_ROOT` and `REVIEW_CLONE` match the first Worker's, also with a custom `REVIEW_CLONE`. With the `monitor` pane closed, `MONITOR_PANE_ID` is empty and the Worker still starts.
* [ ] A second call creates `worker-3`; if `worker-2` was closed, its number is used again.
* [ ] A test per reason to stop listed above shows that no pane was created. A failure after the split leaves no extra pane.
* [ ] A running server that carries a forwarding variable is refused, and the new pane unsets them before anything else runs.
* [ ] Labels in another project's workspace are ignored.
* [ ] In the main checkout, `just herdr-start` behaves as before; its tests pass unchanged.
* [ ] The test with the real `herdr` leaves a running live server and its panes alone.
* [ ] `review-task` no longer offers `$WORKER_PANE_ID` as an equal alternative to the pane in the handoff.
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats`
* `just check-template`
