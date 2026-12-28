---
id: "tpl-050"
title: "herdr-stop closes the workspace, and agents that Herdr resumed are not taken for a prepared workspace"
status: completed
priority: medium
dependencies: ["tpl-044"]
touches:
  - "justfile"
  - "scripts/herdr-stop.sh"
  - "scripts/herdr-start.sh"
  - "tests/herdr-start.bats"
  - "tests/init-project.bats"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "herdr", "guards", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-28
---

# No Resumed Agents After a Herdr Restart

## Reference

* The `FOLLOW-UP:` in `tpl-045`'s worklog
* `docs/adr/0010-vscode-credential-forwarding.md` (what every pane must be stripped of)
* `tasks/template-repo-task/tpl-047-herdr-start-check-order-and-no-local.md` changes the same script. Either task can go first.

## Context & Scope

When a Herdr server starts, it restores the saved workspaces and resumes the agents in them itself (`claude --resume`, `agy --conversation`; `session.resume_agents_on_restore`, true by default in 0.9.5). These agents lack everything `just herdr-start` sets up: the variables (`REVIEWER_PANE_ID`, `REVIEW_CLONE`, …), the flags of the CLIs, and the `unset` prefix against forwarded credentials. `tpl-044` assumed that a restored workspace has no agents, so `just herdr-add-worker` accepts one.

In scope:
1. **`just herdr-stop`** closes this project's workspace before it stops the server, so there is nothing to restore. It runs a new `scripts/herdr-stop.sh`, because `herdr-start.sh` first resolves the CLIs and runs guards, and neither may keep a server from being stopped: `herdr-start.sh` itself tells the user to run `just herdr-stop` when the server carries forwarding variables.
   * The project's name is resolved as in `herdr-start.sh`, so it also works from a task worktree. All workspaces with that label are closed, others stay.
   * If the workspace can't be found or closed, it warns and still stops the server. Without a running server it says so and exits 0 (today: an error and exit 1).
   * **It must survive its own pane.** Run in the `monitor` pane, it closes the pane it runs in. Tested: a plain script ends right there and the server keeps running. Under `setsid` it survives the close, but with `set -e` its next write to the closed terminal ends it, again before the stop. With `setsid` and its output redirected, it finishes. So in a Herdr pane, print everything the user should read first, then detach and redirect stdout and stderr.
   * **In any other terminal it stays synchronous:** it returns when the server is down, with its output visible and the right exit code, so `just herdr-stop && just herdr-start` can't meet a server that is still stopping.
2. **`just herdr-start`** covers a restart without `herdr-stop`, such as a container restart or a crash. If the script had to start the server itself, every workspace with the project's label can only be a restored one: it says so, closes them all and creates a fresh one. If the server was already running, it refuses as today.
3. **`just herdr-add-worker`** refuses if the agent in the `reviewer` pane was not started by `herdr-start`. This covers a restored workspace that the human opened with plain `herdr`. `herdr pane process-info --pane <id>` lists the PIDs of the pane's foreground processes; at least one must have `WORKER_PANE_ID` in `/proc/<pid>/environ`. Read names only, never values, like `forwarding_vars_in_process`. Don't use a marker file or the pane IDs instead: a restored workspace keeps its IDs. If this can't be determined, it refuses. The message says to close the workspace and run `just herdr-start`.
4. **`README.md` and `explainer/index.html`:** `herdr-stop` closes the workspace and ends the agents' conversations, so don't run it while an agent is in the middle of a task. Code, task state and worklogs stay in the worktrees. The new script is listed where the others are.

What was tested with the real Herdr 0.9.5, on a separate server: after `server stop` alone the workspaces come back; a workspace closed before the stop doesn't, while another project's does; after `kill -9` of the server the workspace comes back. The first successful `herdr workspace list` of a new server already named all restored workspaces (6 of 6, in 8 starts), and `herdr server stop` returned with the server down (5 of 5).

Out of scope:
* Changing `session.resume_agents_on_restore`: it belongs to the user's Herdr config, or needs a new base image.
* Giving resumed agents the missing setup.
* Repairing a workspace opened with plain `herdr` after a restart, beyond point 3.

## Acceptance Criteria

* [ ] After `just herdr-stop` and a new server start, the project's workspace is gone and another project's workspace is still there.
* [ ] `just herdr-stop` run from a pane of the workspace it closes still stops the server, also if something is printed after the close.
* [ ] In another terminal, `just herdr-stop` returns only when the server is down. Without a running server it exits 0.
* [ ] It stops a server that carries forwarding variables, and it works with an invalid `.agenticwork.json` on `main`.
* [ ] `just herdr-stop` stops the server when there is no such workspace and when the workspace list can't be read or the close fails; in the last two cases it warns.
* [ ] It also works from a task worktree.
* [ ] When `herdr-start` starts the server and finds restored workspaces of the project, it closes all of them, but no other project's, and creates a fresh one.
* [ ] When the server was already running, an existing workspace is still refused and not closed.
* [ ] `herdr-add-worker` creates no pane if the Reviewer's processes lack `WORKER_PANE_ID` or can't be read, and prints no value from an environment.
* [ ] `herdr-add-worker` still works in a workspace that `herdr-start` created.
* [ ] A test with the real `herdr`, on a separate server like the one from `tpl-044`, covers the stop from inside a pane, the restore, and that a new server's first workspace list already contains the restored workspaces. It leaves a running live server and its panes alone.
* [ ] Derived projects keep the new script: `tests/init-project.bats` checks for `scripts/herdr-stop.sh` next to `scripts/herdr-start.sh`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats tests/init-project.bats`
* `just check-template`
* Don't try it on the live workspace, which holds the Worker's own pane. After the merge, the human repeats `tpl-045`'s restore check with real agents: close nothing, run `herdr server stop`, start plain `herdr`, then `just herdr-add-worker` must refuse.
