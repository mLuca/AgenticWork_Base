---
id: "tpl-046"
title: "Serialize fake_running_server tests in tests/herdr-start.bats so parallel gates don't collide"
status: pending
priority: high
dependencies: []
touches:
  - "tests/herdr-start.bats"
tags: ["template-maintenance", "herdr", "tests"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats"
---

# Serialize `herdr server` Tests in `tests/herdr-start.bats`

## Reference

* `docs/adr/0010-vscode-credential-forwarding.md` (`scripts/herdr-start.sh` inspects every `herdr server` process in the container)
* `FOLLOW-UP:` from `tpl-041`'s worklog: `tests/herdr-start.bats` failed in `'refuses to reuse a running Herdr server that carries VSCODE_IPC_HOOK_CLI'` while `worker-2` ran its gate for `tpl-036` at the same time.

## Context & Scope

`scripts/herdr-start.sh` deliberately inspects every `herdr server` process in the container (`pgrep -f '^([^ ]*/)?herdr server$'`), so no leaked server can slip past ADR-0010's guard. Because `tests/herdr-start.bats` spawns real background processes with argv `herdr server` (`fake_running_server`), two concurrent `just check-template` or `bats` runs in the same container (parallel Workers, or Worker and Reviewer) see each other's fake servers: one run's dirty server triggers the wrong error message in another run, vanishes between `pgrep` and `/proc/<pid>/environ`, or breaks the clean-server reuse test.

In scope:
* **Serialize `herdr server` tests across concurrent `bats` runs:** acquire a shared lock file under `${TMPDIR:-/tmp}` (for example with `flock`) before calling `skip_if_real_herdr_server` or `fake_running_server`, and hold it until `teardown` has `kill`ed and `wait`ed on `FAKE_SERVER_PID`.
* **Reusable helper:** structure the lock helper cleanly so later tests in `tests/herdr-start.bats` that start a `herdr server` process (such as `tpl-044`'s test against the real `herdr`) can share the same lock.
* **Clean FD and failure handling:** release the lock even when a test fails or is skipped, and don't leak `bats`'s FD 3 into background processes.
* **Keep `scripts/herdr-start.sh` unchanged:** production code must continue inspecting every `herdr server` process in the container.

Out of scope:
* Modifying `scripts/herdr-start.sh` or weakening its server inspection.
* Serializing unrelated bats test files.

## Acceptance Criteria

* [ ] Two concurrent `bats tests/herdr-start.bats` loops (e.g., 5 iterations each in parallel) pass reliably without cross-test interference.
* [ ] The lock is released on success, failure, and skip, only after `FAKE_SERVER_PID` has exited.
* [ ] Only `tests/herdr-start.bats` changes (`scripts/herdr-start.sh` is untouched).
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats`
* Two concurrent 5-iteration loops of `bats tests/herdr-start.bats` both exit 0.
* `just check-template`
