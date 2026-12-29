---
id: "tpl-069"
title: "captain.sh check-pr: decide whether a Captain may merge a reviewed commit, without changing anything"
status: pending
priority: medium
dependencies: ["tpl-068"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
tags: ["template-maintenance", "host-modes", "github"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/captain.bats"
---

# The Conditions for a Captain's Merge

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.5 (conditions 1 to 7), §4.6, §5
* `docs/adr/0015-host-assistant-modes.md` Decision 4

## Context & Scope

In scope: `check-pr <pr> <sha> --key <key> [--reviewer <name>] [--repairs-main]`. It checks everything that `merge` (`tpl-070`) needs, writes nothing to GitHub, and prints the author, the merge method and the gate changes. Exit 0: may be merged; 2: a condition fails, with its name; 1: an answer that can't be read. Nothing is assumed to be fine.
* **Update the clone first,** with the function of `tpl-067`, and stop if the script itself changed.
* **All seven conditions of spec §4.5.** For a PR by the login's own account, `--reviewer` is always required.
* **From commits, not from GitHub's file list:** fetch `refs/pull/<pr>/head` into the clone, require that it is `<sha>`, and compare `origin/main...<sha>` with `--literal-pathspecs`, `--name-only` and `--no-renames`. The protected paths are one list in the script.
* **Task state at `<sha>`:** the frontmatter parser that `just check-task-approvals` uses. A `task/*` branch belongs to the task with the longest matching id, as in `scripts/agent-flow.sh`. A PR that turns a task tagged `human` on `main` into `completed` is refused, whatever its branch is, also if it moves the file.
* **Checks:** on `<sha>` every required check is green; on the latest commit of `main` none has failed. Only the latest run of a check counts, as in `scripts/template/host-release.sh`.
* **Method:** the first of merge, squash and rebase allowed by the rulesets of `main` and by the repository settings.
* **Gate changes:** the built-in list of `scripts/agent-pr.sh` plus `pr.gate_paths`. The host has no `jq`, so extract the array with the host's tools and stop on anything that can't be read safely. A test compares the built-in list with the one in `agent-pr.sh`.

Out of scope:
* Reviewing and merging: `tpl-070`.

## Acceptance Criteria

* [ ] For each condition, and for each protected path, one test shows the refusal and its reason.
* [ ] The stubbed `gh` never records a write.
* [ ] A renamed protected file, a PR with more than 100 files, and a `human` task completed on a `plan/*` branch are caught.
* [ ] A failed check that was rerun to green doesn't count as failed; one that is still running on `<sha>` is not green.
* [ ] `--repairs-main` skips only the check of `main`.
* [ ] If the update changes the script, nothing else happens in that call.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats`, with `gh` stubbed and a local repository as GitHub
* `just check-template`
