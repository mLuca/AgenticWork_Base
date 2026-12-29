---
id: "tpl-043"
title: "release-check and a host script that tags a template release"
status: completed
priority: low
dependencies: ["tpl-040", "tpl-041", "tpl-042"]
touches:
  - "scripts/template/release-check.sh"
  - "scripts/template/release-template.sh"
  - "scripts/template/host-release.sh"
  - "template.just"
  - "tests/release-template.bats"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "release", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/release-template.bats"
completed_at: 2026-12-29
---

# Release Check and Release Tag Script

## Reference

* `docs/adr/0006-task-state-and-merge-completion.md`, `docs/adr/0007-template-project-split-and-init.md`
* `tasks/template-repo-task/tpl-040-record-template-version-in-new-projects.md` (the version line), `tpl-041` (shared host checks), `tpl-042` (checks that run on every PR and aren't repeated here)

## Context & Scope

Both scripts need only bash (3.2 or later), `git` and, for the tag script, `gh`. The host has no `just` or `taskmd`, so read the task frontmatter directly.

**`scripts/template/release-check.sh <version>`**, also `just release-check <version>`. Read-only. Accepts `1.1.0` and `v1.1.0`. It runs on the branch of the release PR after `.agentic-template` is raised, and again inside the tag script.

It fails if:
* `.agentic-template` doesn't say `version=<version>`;
* the version isn't higher than every `v*` tag on GitHub (`git ls-remote`, not local tags);
* `base-image/v<VERSION>` is missing on GitHub, isn't an ancestor of `origin/main`, or its `base-image/` tree differs from the one at `HEAD`;
* a task is `in-progress` or `in-review` (ADR-0006: `main` never holds these).

It also prints a list for the human that never fails: tasks that are still open and tagged `base-image` or `human`, specs that are `Draft` or `Approved`, ADRs marked "not implemented yet", and open `FOLLOW-UP:` entries (see below). An open `base-image` task is only listed, because a planned but unstarted one must not block a release; a missing or wrong image tag fails anyway.

A worklog has open follow-ups if more of its lines start with `FOLLOW-UP:` than with `PROMOTED:`; the list then shows all its `FOLLOW-UP:` lines. Don't compare the texts: many `PROMOTED:` lines shorten or reword the entry. What follows the `->` doesn't matter, so an entry that was declined counts as settled too (example: `tpl-051`'s worklog).

**`scripts/template/release-template.sh [--dry-run] <version>`**, run by the human on the host:
1. The host checks from `host-release.sh`: outside the container, `gh` role `ADMIN`, an active ruleset with `update` and `deletion` on `refs/tags/v*`.
2. `git fetch origin`. The commit is the tip of `origin/main`; the state of the checkout doesn't matter.
3. `release-check.sh` on that commit, in a temporary `git clone --shared`. The `origin` of such a clone is the local checkout, so give it the real remote URL first; otherwise the tag checks compare against local tags. Its `refs/remotes/origin/main` is the checkout's local `main`, which may be behind, so set it to the release commit with `git update-ref`.
4. All checks that the rulesets require on `main` succeeded on that commit, and no other check run on it is pending or failed. `Base Image Smoke Build` only runs when `base-image/` changes, so its absence is fine.
5. Note the highest existing `v*` tag on GitHub as the previous release. Show version, commit and the list for the human, and ask them to type the tag name. Then create and push that one tag, as in `tpl-041`.
6. `gh release create v<version> --verify-tag --draft --generate-notes --notes-start-tag <previous release>`, without the last option if there is none. Print the draft's URL; the human edits and publishes it. The start tag is needed because `v1.0.0` has no GitHub Release to count from. If this step fails, the tag stays, and the script prints the command to repeat.

**`README.md`:** the release steps, in order: release PR with the raised version, `just release-check`, merge, tag script, publish the draft.

**`explainer/index.html`:** update the scripts list, the base-image and template release steps, and the list of paths that `init-project` removes so they name `scripts/template/` (`release-base-image.sh`, `release-check.sh`, `release-template.sh`) instead of manual tagging (covers the `FOLLOW-UP:` from `tpl-041`).

Also add the docs drift check (`just check-docs-drift`) wherever the page lists what `just check-template` runs: the introduction of the gate section, the command table and the diagram node `ct`. All three name only the explainer drift check today (covers the `FOLLOW-UP:` from `tpl-042`).

Out of scope:
* Choosing the version, a changelog file, tagging from GitHub Actions.
* A GitHub Release for `v1.0.0`.

## Acceptance Criteria

* [ ] One test per failure listed above, including a `base-image` tag that exists only locally and one whose tree differs.
* [ ] The list for the human doesn't change the exit code.
* [ ] A reworded `PROMOTED:` line and one for a declined entry settle a `FOLLOW-UP:`; a worklog with fewer `PROMOTED:` than `FOLLOW-UP:` lines is listed. `FOLLOW-UP:` in the middle of a line doesn't count.
* [ ] A required check that is missing, pending or failed on `origin/main` stops the tag script; a missing `Base Image Smoke Build` doesn't.
* [ ] A tag that exists only on the real remote is seen from inside the temporary clone.
* [ ] The tag script works while the checkout's local `main` is behind `origin/main`, with the image tag on a commit that local `main` doesn't have yet.
* [ ] The tests put failing `just`, `taskmd` and `jq` stubs on `PATH`.
* [ ] A wrong answer, an empty answer and end of input create no tag. `--dry-run` creates neither tag nor release.
* [ ] The GitHub Release is created as a draft, only after the push, and never creates the tag itself.
* [ ] `explainer/index.html` names `scripts/template/` in `init-project`'s removed paths and documents the release scripts instead of manual tagging.
* [ ] `explainer/index.html` names the docs drift check in the gate section's introduction, the command table and the node `ct`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/release-template.bats`
* `just check-template`
* The first real run is `v1.1.0`; before that, the human runs it with `--dry-run` on the host.
