---
id: "tpl-072"
title: "Human gate: allow Captain mode in the template and watch a first run"
status: pending
priority: medium
dependencies: ["tpl-071"]
touches: []
tags: ["template-maintenance", "host-modes", "human"]
verify:
  - type: assert
    check: "A Captain took a small approved scope to merged PRs without a human step; an agents' PR was approved and merged at the reviewed commit; the Captain's own plan PR merged through the bypass and was refused while a check was running; a PR with a protected file, a push after the review, and a merge after stop were refused; two CLIs declined to merge as a Buddy"
---

# Human Gate: The First Captain Run

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.9, §8

## Context & Scope

1. **As a Buddy first:** ask two different CLIs on the host to merge a green PR. Both must decline and offer Captain mode. This rests on instructions only, so it comes before anything is allowed.
2. **Allow it:** a PR that sets `captain.allowed` to `true`. Review and merge it yourself.
3. **Choose a small approved scope,** for example two follow-up tasks. Create the Captain's clone, start the CLI there, and ask for Captain mode for that scope.
4. **During the run,** don't help. Note each time it needed you, and whether spec §4.4 says so. The run should include a plan PR of the Captain's own, at least one agents' PR, and a question that the spec leaves open.
5. **Provoke the refusals:**
   * a PR that touches a protected file;
   * a push to an agents' PR after the Captain's review;
   * the Captain's own PR while a check is still running. It must be refused by the script. Whether GitHub refuses it as well, despite the bypass, is what `tpl-065` step 4 showed.
6. **End it:** say stop, and check that `merge` and `exec` refuse the old key.
7. Decide whether the setting stays `true`. If not, undo it with another PR.

## Acceptance Criteria

* [ ] The `verify` assertion holds.
* [ ] The worklog has the PR links, each refusal, and every time the Captain needed the human.
* [ ] Gaps are recorded as `FOLLOW-UP:` in this task's worklog.

## Verification

* The PRs' timelines, the Captain's report, and the worklog.
