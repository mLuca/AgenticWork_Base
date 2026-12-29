---
id: "tpl-066"
title: "Add captain.allowed to .agenticwork.json, valid only with the approval gate"
status: pending
priority: medium
dependencies: ["tpl-065", "tpl-075"]
touches:
  - "scripts/agent-config.sh"
  - "README.md"
  - "tests/agent-config.bats"
tags: ["template-maintenance", "host-modes", "project-config"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/agent-config.bats tests/docs-drift.bats"
---

# The Setting That Permits Captain Mode

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.2, §4.8
* `docs/adr/0015-host-assistant-modes.md` Decision 2, `docs/adr/0014-project-configuration.md`

## Context & Scope

In scope:
* `captain.allowed`: boolean, default `false`. It permits Captain mode and never starts it.
* `true` is an error unless `github.merge_gate` is `approval`, and the message names both keys. It is the reader's first rule across two keys; `get` and `validate` both apply it.
* The row in the settings table of `README.md` (`just check-docs-drift` compares the two).

Out of scope:
* Setting it in the template's own `.agenticwork.json`: `tpl-073`.
* The script that reads it on the host (`tpl-067`), and other docs (`tpl-072`).

## Acceptance Criteria

* [ ] Without the key, `get captain.allowed` prints `false`; a value that isn't a boolean is rejected by name.
* [ ] `true` with `human`, or without a `merge_gate`, is rejected by `get` and `validate`; with `approval` it is accepted.
* [ ] `just check-template` passes.

## Verification

* `bats tests/agent-config.bats tests/docs-drift.bats`
* `just check-template`
