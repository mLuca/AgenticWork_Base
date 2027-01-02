---
id: "tpl-086"
title: "Let the Captain tests run under bash 3.2, the bash of macOS"
status: completed
priority: low
dependencies: []
touches:
  - "tests/captain.bats"
  - "tests/captain-helper.bash"
  - "tests/captain-protected.bats"
  - "README.md"
tags: ["template-maintenance", "tests", "captain", "approved"]
completed_at: 2027-01-02
---

# The Captain Tests Under bash 3.2

## Reference

* Follow-up of the first Captain run, planned at the human's request on 2027-01-02
* `docs/adr/0015-host-assistant-modes.md`; the comment at the top of `scripts/captain.sh`

## Context & Scope

`scripts/captain.sh` merges with the human's login, and is written for macOS's bash 3.2 as well. Until now only a search for newer constructs (`newer_bash` in `tests/captain.bats`) checked that. On 2027-01-02 a host assistant ran the eight `tests/captain*.bats` files in the image `bash:3.2` (3.2.57, with GNU tools). **No failure came from `captain.sh`.** 135 of 169 tests passed, and the others failed because of the tests themselves. With a trial patch of about 20 lines all 169 passed, in 83 s with four files at a time.

In scope:
* **The fake `docker` in `captain-helper.bash`** (30 tests): in `${text//old/"${new}"}`, bash 3.2 puts the quotes into the result. Without the quotes, bash 5.2 and later replace an `&` in the new text with the old text (`patsub_replacement`). So the stub needs a form that is right in both, for example the unquoted one with `shopt -u patsub_replacement 2>/dev/null || true`.
* **`captain-protected.bats`** (3 tests): `mapfile`. **`captain.bats`** (1 test): `${entry^^}`, and `. <(...)`, which reads nothing in bash 3.2.
* **`newer_bash`** also finds a quoted replacement and `. <(...)` or `source <(...)`. Both run in bash 3.2 without an error, but with a wrong result. `captain.sh` has neither today.
* **The comment above `newer_bash`** says how to run these files under bash 3.2 on a host with Docker, and which packages the image needs for it. The dev container has no Docker.
* **`README.md`,** where it says that macOS hasn't been tested: the script's tests pass under bash 3.2 on Linux, and macOS with its BSD tools remains untested.

Out of scope:
* `scripts/captain.sh` and what a test checks.
* A CI job with bash 3.2: it would need another image and a workflow change, and still not show how BSD tools behave.
* The other test files, which run only in the container and in CI.

## Acceptance Criteria

Before the approval, by the Worker and the Reviewer:

* [x] The 169 Captain tests of today are still there with the same names, and the gate passes. New tests go into `tests/captain.bats`.
* [x] The fake `docker` prints a label, a name and a mount that contain `&` unchanged. A test shows it.
* [x] `newer_bash` names a quoted replacement and both forms of reading from `<(...)`, and still finds nothing in `captain.sh`.

Before the merge, by the human or an assistant on the host, because the dev container has no Docker. This doesn't block the Reviewer's approval:

* [ ] The command in the comment runs the eight files under bash 3.2 without a failure. A comment on the PR has the result.

## Verification

* `bats tests/captain.bats tests/captain-protected.bats tests/captain-exec.bats`, for the Worker while it works; the gate covers them
* The run under bash 3.2 on the host
