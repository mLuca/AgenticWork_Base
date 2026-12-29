---
id: "tpl-061"
title: "setup-github reads the declared tier and merge gate and prints the matching token instructions"
status: completed
priority: high
dependencies: []
touches:
  - "scripts/setup-github.sh"
  - "tests/setup-github.bats"
tags: ["template-maintenance", "approval-gate", "project-config", "github", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/setup-github.bats"
completed_at: 2026-12-29
---

# `setup-github` Follows the Project's Settings

## Spec Reference

* `docs/specs/0003-project-configuration.md` §4.2 (second exception), §4.3 ("Token instructions"), §5
* `docs/adr/0014-project-configuration.md` Decision 2

## Context & Scope

In scope:
* **Read `github.tier` and `github.merge_gate`** from the `.agenticwork.json` of the checkout the script runs in, before anything is changed. It runs on the host with bash 3.2, git and gh, so no `jq` and not `scripts/agent-config.sh`: `grep -oE` on the two key names, as spec §4.2 describes, each including the `:` after it. A path called `tier` in `pr.gate_paths` is not a key. Files with CRLF line endings work too.
* A missing file or key means `2` and `human`. A key that matches more than once, or a value that isn't supported, is exit 1 before any write. Supported here: tiers `0`, `1`, `2` and the gate `human`; `tpl-062` adds `approval`.
* **Print** the tier and the gate it applies before the first change, also in a dry run.
* **Token instructions per tier:** tier 0 says to put no token into `.env`; tier 1 describes the read-only fine-grained token of ADR-0005 (Contents, Pull requests and Actions: Read); tier 2 prints today's text. Tiers 0 and 1 never mention a write token.

The schema gets the `github` keys in `tpl-060` and `tpl-063`. This task doesn't depend on them, because the script has its own extractor.

Out of scope:
* New rulesets, bypass actors and `--yes`: `tpl-062`.

## Acceptance Criteria

* [ ] Without the file, or without the `github` section, the calls and the instructions are the same as today's.
* [ ] Each tier prints only its own instructions.
* [ ] A duplicate key, an unknown tier and an unknown gate (`agent` included) exit 1, name the key, and make no write call.
* [ ] The script still works without `jq` in `PATH`, with a file that has CRLF line endings, and with `"tier"` and `"merge_gate"` as entries of `pr.gate_paths`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/setup-github.bats`
* `just check-template`
