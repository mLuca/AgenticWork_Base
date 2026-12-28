---
id: "tpl-046"
title: "Serialize fake_running_server tests in tests/herdr-start.bats so parallel gates don't collide"
status: completed
priority: high
dependencies: []
touches:
  - "tests/herdr-start.bats"
tags: ["template-maintenance", "herdr", "tests", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats"
completed_at: 2026-12-28
---

# Serialize `herdr server` Tests in `tests/herdr-start.bats`

## Reference

* `docs/adr/0010-vscode-credential-forwarding.md` (`scripts/herdr-start.sh` inspects every `herdr server` process in the container)
* `FOLLOW-UP:` from `tpl-041`'s worklog: `tests/herdr-start.bats` failed in `'refuses to reuse a running Herdr server that carries VSCODE_IPC_HOOK_CLI'` while `worker-2` ran its gate for `tpl-036` at the same time.

## Context & Scope

`scripts/herdr-start.sh` deliberately inspects every `herdr server` process in the container (`pgrep -f '^([^ ]*/)?herdr server$'`), so no leaked server can slip past ADR-0010's guard. Because `tests/herdr-start.bats` spawns real background processes with argv `herdr server` (`fake_running_server`), two concurrent `just check-template` or `bats` runs in the same container (parallel Workers, or Worker and Reviewer) see each other's fake servers: one run's dirty server triggers the wrong error message in another run, vanishes between `pgrep` and `/proc/<pid>/environ`, or breaks the clean-server reuse test.

In scope:
* **Serialize `herdr server` tests across concurrent `bats` runs:** acquire a shared lock at a **fixed path under `/tmp`** (e.g. `/tmp/agenticwork-herdr-start-bats.lock`, not `${TMPDIR:-/tmp}`, so runs with different `TMPDIR` values still share one lock) before calling `skip_if_real_herdr_server` or `fake_running_server`, and hold it until `teardown` has `kill`ed and `wait`ed on `FAKE_SERVER_PID`.
* **Bounded wait (`flock -w`):** wait with a timeout (`flock -w`, overridable for testing so a timeout check runs fast) and fail with a clear error message naming the lock path instead of hanging forever if a lock is stuck.
* **Close the lock FD (and `bats`'s FD 3) in spawned children:** when starting `fake_running_server`, close both the lock's file descriptor and FD 3 so a surviving fake server after `SIGKILL` cannot keep holding the lock and block every later gate.
* **Reusable helper:** structure the lock helper cleanly so later tests in `tests/herdr-start.bats` that start a `herdr server` process (such as `tpl-044`'s test against the real `herdr`) can share the same lock.
* **Keep `scripts/herdr-start.sh` unchanged:** production code must continue inspecting every `herdr server` process in the container.

Out of scope:
* Modifying `scripts/herdr-start.sh` or weakening its server inspection.
* Serializing unrelated bats test files.

## Acceptance Criteria

* [ ] Deterministic collision check: holding the lock while a second fake `herdr server` with `REMOTE_CONTAINERS_IPC` is running (which fails the `VSCODE_IPC_HOOK_CLI` test without the lock) causes `bats tests/herdr-start.bats` to wait until the fake server exits and the lock is released, then pass—even when the two runs use different `TMPDIR` values.
* [ ] A spawned `fake_running_server` child does not hold the lock FD open (a `SIGKILL` of the test process does not leave the lock held).
* [ ] Holding the lock past the `flock -w` timeout fails with a clear message naming the lock file instead of hanging.
* [ ] The lock is released on success, failure, and skip, only after `FAKE_SERVER_PID` has exited.
* [ ] Only `tests/herdr-start.bats` changes (`scripts/herdr-start.sh` is untouched).
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats`
* Deterministic wait-and-pass check with a background fake `herdr server` (`REMOTE_CONTAINERS_IPC`) holding the lock (and with a different `TMPDIR`), plus the `SIGKILL` / FD-closure and timeout checks above.
* `just check-template`
