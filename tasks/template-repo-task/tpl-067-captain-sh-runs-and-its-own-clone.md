---
id: "tpl-067"
title: "captain.sh: start, stop and status of a Captain run, only from its own clone of GitHub's main"
status: pending
priority: medium
dependencies: ["tpl-066"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
  - "tests/init-project.bats"
tags: ["template-maintenance", "host-modes", "github"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/captain.bats tests/init-project.bats"
---

# A Captain Run and Where It Lives

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.2, §4.6, §5
* `docs/adr/0015-host-assistant-modes.md` Decisions 2 and 5

## Context & Scope

In scope, for the new `scripts/captain.sh` (bash 3.2, `git` and `gh`; no `just`, no `jq`):
* **Where it may run:** only in `~/.agenticwork/<owner>/<repo>/main`, a clone of `https://github.com/<owner>/<repo>` with `main` checked out and no local changes. In the container it refuses at once. The usage text shows how to create the clone.
* **Update:** `start` fast-forwards the clone to GitHub's `main` first. If that changes `scripts/captain.sh`, it stops and asks to be run again. `tpl-069` reuses this.
* **`start "<scope>" --workspace <path> [--hours <n>] [--replace]`:** checks `captain.allowed` and `github.merge_gate` in the clone (anchored `grep -oE`, as `scripts/setup-github.sh` does), that a qualifying approval rule is active on `main` (the three settings of `tpl-063`), and that the login has admin rights. Then it writes the record and prints the run key.
* **The record** is a `key=value` file next to the clone, readable only by the user: key, scope, start, end if there is a limit. The workspace path is kept separately, so it survives the end of a run.
* **`stop --key <key>`** and **`status`**, which shows the record, whether the project allows a run, and the open agent PRs. `status` never prints the key.
* Functions for the later commands: is there an active run, and does this key belong to it.

The key prevents mix-ups between conversations. It is not a secret and no proof that the human asked; the script's comments say so.

Out of scope:
* `exec` and `herdr` (`tpl-068`), `check-pr` and `merge` (`tpl-069`, `tpl-070`), and all docs and skills (`tpl-071`, `tpl-072`).

## Acceptance Criteria

* [ ] It refuses in the container, outside the expected path, on another branch than `main`, with local changes, and with an origin other than the repository's.
* [ ] `start` refuses, naming the reason, when the project doesn't allow it, the gate isn't `approval`, no qualifying rule is active, the login isn't an admin, the scope is empty, or a run is active and `--replace` is missing.
* [ ] After `start --replace`, the old key is refused. `stop` refuses a missing or wrong key, and `status` never prints the key.
* [ ] An entry called `allowed` or `merge_gate` in `pr.gate_paths` isn't taken for the key.
* [ ] `--hours` accepts whole numbers from 1; `0`, `-1`, `1.5` and text are refused.
* [ ] Without `--hours` a run never ends by itself; with it, the run is over afterwards, and `status` says so.
* [ ] When the update changes the script, nothing else happens in that call.
* [ ] `just init-project` keeps `scripts/captain.sh`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats tests/init-project.bats`, with `gh` stubbed, a local repository as GitHub, and `HOME` in the test's directory
* `just check-template`
