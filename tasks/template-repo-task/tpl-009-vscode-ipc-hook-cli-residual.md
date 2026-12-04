---
id: "tpl-009"
title: "Assess and strip VSCODE_IPC_HOOK_CLI from the Herdr server and agent panes"
status: completed
priority: medium
dependencies: ["tpl-008"]
touches:
  - "scripts/herdr-start.sh"
  - "docs/adr/0010-vscode-credential-forwarding.md"
  - "tests/"
tags: ["template-maintenance", "security", "adr-0010", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-04
---

# Assess and Strip `VSCODE_IPC_HOOK_CLI` from Agent Panes

## Reference

* `docs/adr/0010-vscode-credential-forwarding.md` (Consequences → Residual)

## Context & Scope

While implementing `tpl-008`, a Herdr server started by the sanitized `scripts/herdr-start.sh` still carried `VSCODE_IPC_HOOK_CLI` (names-only check of `/proc/<pid>/environ`). This variable is the `code` CLI's channel to the host VS Code window. It is not a git credential path, so `tpl-008` left it alone, but it is another host IPC handle reachable from agent panes.

In scope:
* Determine what an agent can do through `VSCODE_IPC_HOOK_CLI` (for example open files or URLs in the host window, or install extensions) without exercising anything destructive.
* If it is a meaningful host-side capability, add it to the forwarding variable list in `scripts/herdr-start.sh` (server start, pane prefix, running-server refusal) and record the finding in ADR-0010 (or a superseding ADR if ADR-0010 is already accepted).

Out of scope:
* Host-side VS Code settings beyond what ADR-0010 already records.

## Acceptance Criteria

- [ ] The capability exposed by `VSCODE_IPC_HOOK_CLI` is documented with evidence.
- [ ] If stripped: a pane started by `just herdr-start` has no `VSCODE_IPC_HOOK_CLI`, and the running-server refusal covers it.
- [ ] `shellcheck` and `just check-template` pass.

## Verification

```bash
just check-template
```
