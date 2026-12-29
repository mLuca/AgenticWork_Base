---
id: "tpl-068"
title: "captain.sh exec and herdr: run recipes and Herdr commands in the project's dev container"
status: pending
priority: medium
dependencies: ["tpl-067"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
tags: ["template-maintenance", "host-modes"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/captain.bats"
---

# Reaching the Container

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.6, §5

## Context & Scope

In scope:
* **`exec [--key <key>] [--workspace <path>] <recipe> [<args>]`** runs `just <recipe>` in the main checkout of the container; **`herdr [...] <args>`** runs the container's `herdr`. The image's working directory is `/home/dev`, so `docker exec` needs `-w` with the folder where the container mounts the workspace, read from the container itself. No `-t`: a terminal would put carriage returns into the envelopes. Output and exit code pass through unchanged, so the recipes' envelopes and exit codes 2 and 3 stay usable.
* **Keys:** while a run is active, the right key is required. A key that belongs to no active run is always refused, also after its time limit. Without a run, no key is needed (Buddy).
* **Finding the container** by the label `devcontainer.local_folder` and the workspace path, from `--workspace` or else the path kept by `start`. The comparison ignores case, the kind of slash and a trailing slash, and treats `/e/dev/x`, `E:/dev/x` and `e:\dev\x` as the same folder. The label on a Windows host looks like `e:\dev\AgenticWork_Base`. Anything but exactly one running match exits 1 and lists what was found.
* **Arguments** reach the recipe exactly as given, with spaces, quotes and line breaks. Git Bash must not rewrite paths (`MSYS_NO_PATHCONV=1`).

Out of scope:
* Starting or rebuilding a container.

## Acceptance Criteria

* [ ] Each path spelling above finds the container; no match, two matches and a stopped container exit 1.
* [ ] The key rules hold, including a replaced run and one past its limit.
* [ ] A test passes arguments with spaces, single and double quotes, `$` and a line break, and compares what arrives.
* [ ] Exit codes 0 to 3 pass through.
* [ ] `docker exec` is called with the right `-w` and without `-t`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats`, with `docker` stubbed
* `just check-template`
