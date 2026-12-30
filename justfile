set shell := ["bash", "-euo", "pipefail", "-c"]

# Template-only recipes (check-template, init-project, ...); deleted by `just init-project` (ADR-0007).
import? 'template.just'

# Show available recipes
default:
    @just --list

# ==============================================================================
# Deterministic Verification Gate (MUST pass before any task moves to in-review)
# ==============================================================================

# Run the complete project deterministic verification gate
# Fails loudly until Task 001 replaces the placeholder recipes below.
check: validate-tasks validate-config fmt-check lint typecheck test
    @echo "==> [just check] All verification checks passed."

# Validate driangle/taskmd task frontmatter (fails loudly if taskmd is missing)
validate-tasks:
    @command -v taskmd >/dev/null 2>&1 || { echo "ERROR: taskmd not found in PATH (run inside devcontainer)." >&2; exit 1; }
    taskmd validate ./tasks

# Validate the working tree's .agenticwork.json (optional file; ADR-0014), so an invalid value fails the PR that adds it
validate-config:
    @bash ./scripts/agent-config.sh validate

# Lint all tracked shell scripts, Git hooks and bats tests with shellcheck (discovered via git, so deleting one never breaks this)
lint-shell:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v shellcheck >/dev/null 2>&1 || { echo "ERROR: shellcheck not found in PATH." >&2; exit 1; }
    existing() { while IFS= read -r f; do [ ! -f "${f}" ] || printf '%s\n' "${f}"; done; }
    listed="$(git ls-files '*.sh' '*.bash' .githooks/)"   # fails loudly outside a usable git checkout
    listed_bats="$(git ls-files '*.bats')"
    mapfile -t files < <(existing <<<"${listed}")
    mapfile -t bats_files < <(existing <<<"${listed_bats}")
    [ "${#files[@]}" -gt 0 ] || { echo "ERROR: no shell scripts found to lint." >&2; exit 1; }
    printf '    %s\n' "${files[@]}" "${bats_files[@]}"
    # Both calls always run, so that one run shows every finding.
    rc=0
    shellcheck "${files[@]}" || rc=1
    # Bats runs every @test in a subshell, so SC2030 and SC2031 report normal test code, and SC2016
    # reports literal $ and backticks in fixtures. Only here: in a script they are real findings.
    [ "${#bats_files[@]}" -eq 0 ] || shellcheck --exclude=SC2016,SC2030,SC2031 "${bats_files[@]}" || rc=1
    exit "${rc}"

# Validate tracked JSON files; comments and trailing commas only where the tools allow them (devcontainer.json, .vscode/, ...)
validate-json: validate-config
    #!/usr/bin/env bash
    set -euo pipefail
    command -v node >/dev/null 2>&1 || { echo "ERROR: node not found in PATH." >&2; exit 1; }
    listed="$(git ls-files '*.json' '*.jsonc')"   # fails loudly outside a usable git checkout
    mapfile -t files < <(while IFS= read -r f; do [ -f "${f}" ] && printf '%s\n' "${f}"; done <<<"${listed}")
    [ "${#files[@]}" -gt 0 ] || { echo "No JSON files to validate."; exit 0; }
    printf '    %s\n' "${files[@]}"
    node scripts/validate-jsonc.js "${files[@]}"

# TODO (Task 001): Replace placeholders below with your project's real checks.
# These intentionally fail loudly so `just check` can never report a false green.
fmt-check:
    @echo "ERROR: fmt-check is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

lint:
    @echo "ERROR: lint is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

typecheck:
    @echo "ERROR: typecheck is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

test:
    @echo "ERROR: test is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

# ==============================================================================
# taskmd Convenience Recipes
# ==============================================================================

# List all tasks
tasks:
    taskmd list

# Recommend the next unblocked pending task
next:
    taskmd next

# Show conflict-free parallel execution tracks
tracks:
    taskmd tracks

# Render ASCII dependency graph
graph:
    taskmd graph --format ascii

# Launch taskmd local Kanban web dashboard on port 8080
board:
    taskmd web start

# taskmd's own default, 60 seconds, is too short for a full gate.
# Run a task's verify: checks; <timeout> is in seconds per command (default: verify.timeout_seconds of .agenticwork.json on main)
verify id timeout="":
    #!/usr/bin/env bash
    set -euo pipefail
    timeout={{quote(timeout)}}
    [ -n "${timeout}" ] || timeout="$(bash ./scripts/agent-config.sh get verify.timeout_seconds)"
    taskmd verify {{quote(id)}} --timeout "${timeout}"

# ==============================================================================
# Task Lifecycle Helpers (ADR-0006; logic in scripts/task-workflow.sh)
# ==============================================================================
# Envelopes go to stdout; progress and gate output go to stderr.

# Read-only: list local task/* branches and the task status committed on each (main holds only pending/completed)
active base="main":
    @bash ./scripts/task-workflow.sh active {{quote(base)}}

# Worker: run the gate and record its pass, set in-review, log the handoff, commit tasks/, print the [HANDOFF:REVIEW] envelope
handoff id round note="":
    @bash ./scripts/task-workflow.sh handoff {{quote(id)}} {{quote(round)}} {{quote(note)}}

# Reviewer: write the verdict into $WORKER_TREE/tasks (never commits there) and print the reply envelope
verdict id kind round summary:
    @bash ./scripts/task-workflow.sh verdict {{quote(id)}} {{quote(kind)}} {{quote(round)}} {{quote(summary)}}

# Worker: commit tasks/ after a verdict; `complete` sets status completed (keeping tag approved) on [REVIEW:APPROVED]
record-verdict id mode="":
    @bash ./scripts/task-workflow.sh record-verdict {{quote(id)}} {{quote(mode)}}

# Worker: take a published task back for the next round (red CI, conflict, change request), or block it after round 3
reopen id reason:
    @bash ./scripts/task-workflow.sh reopen {{quote(id)}} {{quote(reason)}}

# Fail if a task became `completed` since <base> without the `approved` tag (CI runs this on every PR)
check-task-approvals base="origin/main":
    @bash ./scripts/task-workflow.sh check-approvals {{quote(base)}}

# ==============================================================================
# Agent Task Pick-Up (ADR-0012; logic in scripts/agent-flow.sh)
# ==============================================================================
# Exit codes: 0 success, 1 error, 2 nothing to pick, 3 needs host.

# Fetch origin and fast-forward local main, wherever it is checked out (never commits)
sync-main:
    @bash ./scripts/agent-flow.sh sync-main

# Sync main, then create or reuse .worktrees/task-<id> on task/<id>-<slug>; prints the worktree path last
[arg("offline", long="offline", value="--offline", help="skip sync-main (private origin without a token); keeping main fresh is then the human's job")]
start-task id base="" offline="":
    @bash ./scripts/agent-flow.sh start-task {{offline}} {{quote(id)}} {{quote(base)}}

# Sync main, then print the id of the next task an agent may take (exit 2 with the reason when there is none)
[arg("offline", long="offline", value="--offline", help="skip sync-main (private origin without a token); keeping main fresh is then the human's job")]
pick offline="":
    @bash ./scripts/agent-flow.sh pick {{offline}}

# Remove local and remote branches, worktrees and Reviewer-clone branches of merged PRs; prints what was removed and kept
cleanup-merged:
    @AGENT_CALLER_DIR={{quote(invocation_directory())}} bash ./scripts/agent-flow.sh cleanup-merged

# ==============================================================================
# Agent Pull Requests (ADR-0012; logic in scripts/agent-pr.sh)
# ==============================================================================
# Run them in the branch's worktree. Exit codes: 0 success, 1 error, 3 needs host.

# Verify main's rules, run the gate (unless HEAD can rely on its recorded pass), push the branch, open or refresh its draft PR; prints [PR:OPENED] (id: only for tasks)
publish id="":
    @bash ./scripts/agent-pr.sh publish {{ if id == "" { "" } else { quote(id) } }}

# Watch the CI of the pushed HEAD and mark the PR ready on green (wait and ready step: pr.* of .agenticwork.json on main); prints [CI:...] or [PR:CONFLICT]
pr-status id="" minutes="":
    @bash ./scripts/agent-pr.sh pr-status {{quote(id)}} {{quote(minutes)}}

# Close PR <pr>, which the task file must name, with a comment pointing at the task's own PR
close-superseded id pr:
    @bash ./scripts/agent-pr.sh close-superseded {{quote(id)}} {{quote(pr)}}

# ==============================================================================
# GitHub Setup (ADR-0012; human, on the host)
# ==============================================================================

# Human, on the host: apply .github/rulesets/, enable branch deletion on merge, explain the agents' token, all as .agenticwork.json declares ([--dry-run]; [--yes] confirms deleting the approval ruleset)
[positional-arguments]
setup-github *args:
    @bash ./scripts/setup-github.sh "$@"

# ==============================================================================
# Herdr Multi-Agent Workspace Helpers
# ==============================================================================

# Without an argument: WORKER_AGENT / REVIEWER_AGENT, then agents.* of .agenticwork.json on main.
# Example: just herdr-start claude codex
#          just herdr-start agy claude
# Launch a Herdr Worker + Reviewer + Monitor workspace (container-only)
herdr-start worker="" reviewer="":
    bash ./scripts/herdr-start.sh {{quote(worker)}} {{quote(reviewer)}}

# Without an argument: WORKER_AGENT, then agents.worker of .agenticwork.json on main.
# Add another Worker pane (worker-2, worker-3, ...) to the running workspace; the Captain gives it a task ID
herdr-add-worker worker="":
    bash ./scripts/herdr-start.sh --add-worker {{quote(worker)}}

# This ends the agents' conversations: don't run it while an agent is in the middle of a task.
# Close this project's Herdr workspace and stop the persistent headless server
herdr-stop:
    bash ./scripts/herdr-stop.sh

# Only the human decides about updates: no other recipe or skill calls this. Without arguments it lists the
# installed, the image's and the latest versions. The next rebuild brings back the image's versions.
# Example: just update-cli agy          (latest)
#          just update-cli agy 1.6.4
# Human: try another version of claude, codex, agy or herdr in the running container (container-only)
update-cli cli="" version="":
    @bash ./scripts/update-cli.sh {{quote(cli)}} {{quote(version)}}

# Inspect Herdr panes and integration status
herdr-status:
    herdr integration status
    herdr pane list
