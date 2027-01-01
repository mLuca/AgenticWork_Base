---
id: "tpl-081"
title: "just publish: show file names with backticks correctly in the PR body"
status: pending
priority: low
dependencies: ["tpl-079"]
touches:
  - "scripts/agent-pr.sh"
  - "tests/agent-pr-publish.bats"
tags: ["template-maintenance", "host-modes", "agent-prs"]
verify:
  - type: bash
    run: "bats tests/agent-pr-publish.bats"
---

# File Names as Code in the PR Body

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.5 (the list of gate changes), `docs/adr/0012-agent-published-draft-prs.md`
* Follow-up of `tpl-079`

## Context & Scope

`scripts/agent-pr.sh` puts file names between single backticks. A name that contains a backtick ends the code early, and the rest of the name counts as Markdown: it can become a mention, a link or formatting. That happens in the list under **Gate changes**, which tells the reviewer where to look closely. `scripts/captain.sh` solves the same problem with `as_code`.

In scope:
* **The list under Gate changes** and **the path that `link` prints when there is no repository name** use `as_code`, taken over unchanged from `scripts/captain.sh`.
* **A test compares the two copies,** in `tests/agent-pr-publish.bats`. `captain.sh` runs on the host on its own and can't share a library with the container's scripts.
* Names without a backtick look exactly as they do today.

Out of scope:
* The list of commits and the review rounds in the PR body: free text, not file names.
* `scripts/captain.sh` and `tests/captain.bats` (`tpl-080` edits them, perhaps at the same time).

## Acceptance Criteria

* [ ] A gate change whose name contains one backtick, several in a row, or one at its start or end is shown as one code span with the full name.
* [ ] A name such as `` scripts/a`@someone`b `` leaves no text outside the code span.
* [ ] The same holds for the path that `link` prints without a repository name.
* [ ] The body for ordinary names is unchanged, byte for byte.
* [ ] The test fails if `as_code` differs between the two scripts.

## Verification

* `bats tests/agent-pr-publish.bats`
