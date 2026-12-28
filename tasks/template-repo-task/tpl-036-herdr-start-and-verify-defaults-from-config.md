---
id: "tpl-036"
title: "herdr-start and verify take their defaults from .agenticwork.json"
status: completed
priority: medium
dependencies: ["tpl-035"]
touches:
  - "justfile"
  - "scripts/herdr-start.sh"
  - "scripts/agent-config.sh"
  - "tests/herdr-start.bats"
  - "tests/agent-config.bats"
tags: ["template-maintenance", "project-config", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/herdr-start.bats tests/agent-config.bats"
completed_at: 2026-12-28
---

# `herdr-start` and `verify` Use the Config

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.1 (precedence), §4.6

## Context & Scope

In scope:
* **`justfile`:** `herdr-start worker="" reviewer=""` and `verify id timeout=""`, so the recipe defaults don't hide the config.
* **`scripts/herdr-start.sh`:** Worker and Reviewer come from the recipe argument, then `WORKER_AGENT`/`REVIEWER_AGENT`, then `agents.worker`/`agents.reviewer`. Today the recipe always sets both variables, so an empty argument must not override a variable the human exported.
* **`verify`:** an empty timeout resolves to `verify.timeout_seconds`.
* The CLI names the config accepts and the ones `agent_cmd` can launch must be the same. A test compares them, so a new CLI (spec 0002 §4.6) can't be added to only one of the two.

Out of scope:
* `pick`, `pr-status` and `publish`: `tpl-037`.

## Acceptance Criteria

* [ ] Argument, environment variable, config and built-in default win in this order, for both panes.
* [ ] `just verify <id>` uses the configured timeout, and `just verify <id> 30` still uses 30.
* [ ] An invalid config on `main` stops both recipes with the reader's message.
* [ ] A test fails if the config's CLI names and `agent_cmd` differ.
* [ ] `just check-template` passes.

## Verification

* `bats tests/herdr-start.bats tests/agent-config.bats`
* `just check-template`
