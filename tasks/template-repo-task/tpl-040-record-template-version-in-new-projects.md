---
id: "tpl-040"
title: "init-project records which template release a project started from"
status: completed
priority: low
dependencies: []
touches:
  - ".agentic-template"
  - "template.just"
  - "tests/init-project.bats"
  - "README.md"
tags: ["template-maintenance", "release", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/init-project.bats"
completed_at: 2026-12-28
---

# Record the Template Version in New Projects

## Reference

* `docs/adr/0007-template-project-split-and-init.md`
* Requested during the `v1.0.0` release: a project created with GitHub's `--template` has no template tags and no template history, so nothing says which release it came from.

## Context & Scope

In scope:
* **`.agentic-template`** gets a line `version=1.0.0`, the last template release. `init-project` already requires this file and deletes it at the end.
* **`init-project`** writes the version and the date into the `README.md` stub, for example "Created from AgenticWork_Base `v1.0.0` or later, initialized on 2026-12-28". "Or later" is needed because `--template` copies `main`, not the tag.
* **`README.md`** of the template: raising this line is part of the release PR. `just release-check` (`tpl-043`) will enforce it.

Out of scope:
* Bringing later template changes into existing projects.

## Acceptance Criteria

* [ ] The generated README names the version and the date.
* [ ] A missing or malformed version stops `init-project` before it removes anything.
* [ ] A test checks that the tracked version is `X.Y.Z`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/init-project.bats`
* `just check-template`
