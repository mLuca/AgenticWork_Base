---
id: "tpl-035"
title: "Add .agenticwork.json with a validating reader, checked by the gate"
status: completed
priority: high
dependencies: []
touches:
  - ".agenticwork.json"
  - "scripts/agent-config.sh"
  - "justfile"
  - "tests/agent-config.bats"
  - "tests/init-project.bats"
tags: ["template-maintenance", "project-config", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-config.bats tests/init-project.bats"
completed_at: 2026-12-28
---

# Project Configuration: File, Reader, Validation

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.1, §4.2, §4.7 step 1, §7 (step 1)
* `docs/adr/0014-project-configuration.md` Decisions 1–3

## Context & Scope

In scope:
* **`.agenticwork.json`** with `version`, `agents`, `pr` and `verify`, at today's values. `pr.gate_paths` is `["base-image"]`: after `tpl-033` the image holds deny rules, and the built-in gate paths don't list that directory.
* **`scripts/agent-config.sh`,** usable as a library (`agc_get <key>`) and as a command (`get <key>`, `validate [<file>]`):
  * `agc_get` reads `refs/remotes/origin/main:.agenticwork.json`, or local `main` if there's no remote-tracking ref. A missing file or key gives the built-in default.
  * `validate` checks the working tree's file. Without an argument it passes if `.agenticwork.json` is absent, because the file is optional. A `<file>` that is named but missing is an error.
  * Without `jq` on `PATH`, both exit 1 and say so.
  * Both apply the same schema, ranges and `gate_paths` rules as spec §4.1. A `.` segment is refused anywhere (`./scripts`, `a/./b`), because such a path would never match. One trailing `/` is accepted, and `agc_get` returns the path without it.
* **The gate:** a recipe `validate-config`, as a dependency of `check` and of `validate-json`. That way `check-template` and CI's `Validate JSON/JSONC files` step run it without a workflow change, which the agents' token couldn't push.
* **The policy keys aren't in the schema yet.** `github.tier` and `github.merge_gate` come with spec step 2. Until recipes act on them, a `github` section is an unknown key and therefore an error, so nobody can declare a protection that nothing applies.

Out of scope:
* Recipes reading the values: `tpl-036`, `tpl-037`. Docs and task 001: `tpl-038`.

## Acceptance Criteria

* [ ] Missing file and missing key give the defaults of spec §4.1.
* [ ] Unknown keys (`github` included), wrong types, out-of-range values and invalid `gate_paths` entries (`""`, `.`, `./x`, `a/./b`, `/x`, `a/../b`) exit 1 and name the key. Invalid JSON exits 1 as well.
* [ ] `validate` passes without a file, and fails for a named file that is missing. `base-image/` is returned as `base-image`.
* [ ] `agc_get` ignores a changed file in the working tree and on the current branch; `validate` sees it.
* [ ] `agc_get` works from a worktree, a subdirectory, and a repository without `origin`.
* [ ] The same CLI as Worker and Reviewer gives a warning, not an error.
* [ ] `just validate-json` and `just check` fail on an invalid file.
* [ ] `just init-project` keeps `.agenticwork.json` and `scripts/agent-config.sh`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-config.bats tests/init-project.bats`
* `just check-template`
