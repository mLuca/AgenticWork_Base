---
id: "tpl-041"
title: "Host script that builds, verifies and tags a base image release"
status: completed
priority: high
dependencies: []
touches:
  - "scripts/template/release-base-image.sh"
  - "scripts/template/host-release.sh"
  - "tests/release-base-image.bats"
  - "tests/init-project.bats"
  - "template.just"
  - "README.md"
tags: ["template-maintenance", "release", "base-image", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/release-base-image.bats"
completed_at: 2026-12-28
---

# Base Image Release Script

## Reference

* `docs/adr/0007-template-project-split-and-init.md` (image versions, tags and OCI labels)
* `docs/adr/0013-agent-agnostic-guards.md` (Phase 2 will add a bypass for creating tags)
* `tasks/template-repo-task/tpl-027-human-rebuild-base-image-0-2-5.md`: the manual procedure this replaces. Its first build ran on a plan branch and got the wrong revision label.

## Context & Scope

`scripts/template/release-base-image.sh [--dry-run] [--force]`, run by the human on the host. It needs bash (3.2 or later), `git`, `gh` and `docker`; no `just`, `taskmd` or `jq`, which the host may not have. `scripts/setup-github.sh` is the model for messages, `gh` checks and tests.

**Which commit:** `git fetch origin`, then `git log --first-parent -n 1 origin/main -- base-image/VERSION`. Without `--first-parent` this finds the task branch's commit instead of the merge commit that all `base-image/v*` tags point to. If `base-image/` differs between that commit and `origin/main`, stop: it was changed without a version bump.

**Before the build, stop unless:**
* it runs outside the container (`AGENTIC_WORK_CONTAINER` is not `1`) and `gh` has a login with the role `ADMIN`;
* `base-image/v<VERSION>` doesn't exist on GitHub. If it exists at the same commit, say there is nothing to do. Read annotated tags through their `^{}` line in `git ls-remote --tags`;
* a local tag of that name is absent or points at that commit (then use it). A leftover at another commit would otherwise fail only after the long build;
* a ruleset on GitHub with `enforcement: active` covers `refs/tags/base-image/v*` with the rules `update` and `deletion`. Print its bypass actors but don't require an empty list, because ADR-0013 Phase 2 adds one;
* the check `Build and verify agentic-work-base` succeeded on that commit;
* a local `agentic-work-base:<VERSION>` is absent, or its labels name that commit and version (then skip the build). With other labels, stop and explain `--force`.

**Build:** `git clone --shared --no-checkout` into a `mktemp -d` folder, check out the commit detached, run that checkout's `scripts/build-base-image.sh`, and remove the folder with a `trap`. No `git worktree`: `.git/worktrees/` holds paths from inside the container. This was tried on the Windows host while planning: `HEAD` and the line endings are right.

**After the build:** check both OCI labels, show version, commit and labels, and ask the human to type the tag name. Only then create the tag (lightweight, like the existing ones) and push that one ref. Any other answer or end of input stops without a tag. If the push fails, remove the local tag again if this run created it. There is no option that skips the question: the ruleset makes a wrong tag permanent.

**`--dry-run`** runs all checks and prints what it would do; it doesn't build, tag or push.

**Shared code:** put the checks that `tpl-043` needs as well (host only, `gh` login and role, ruleset, check runs, confirm and tag) into `scripts/template/host-release.sh`.

**`init-project`** deletes the folder `scripts/template/` as a whole. `scripts/build-base-image.*` stay where they are, because `.github/workflows/base-image.yml` and the README of existing projects call them there.

**`README.md`:** the base image section names this script for releasing; building without a release stays as it is.

Out of scope:
* A PowerShell twin. Git Bash comes with Git for Windows, and bats can test this script.
* Creating tags from GitHub Actions.

## Acceptance Criteria

* [ ] With a stubbed `gh` and `docker` and a local bare repository as `origin`, a run builds from the merge commit, even if the checkout is on another branch or has uncommitted changes, and the tag points at that commit.
* [ ] Each condition above stops the script before `docker build`, with a message that names the problem.
* [ ] A wrong answer, an empty answer and end of input create no tag, neither locally nor on `origin`. A failed push leaves no local tag.
* [ ] A local tag at another commit stops the script before the build. An annotated tag on `origin` is compared by the commit it points at.
* [ ] The tests put failing `just`, `taskmd` and `jq` stubs on `PATH`, like `tests/setup-github.bats` does for `jq`.
* [ ] A second run after an aborted confirmation reuses the image that was built.
* [ ] A ruleset with bypass actors passes; one that is disabled or lacks `update` or `deletion` doesn't.
* [ ] `--dry-run` calls neither `docker build` nor `git tag` nor `git push`.
* [ ] The temporary folder is gone after success and after a failure, and `.git/worktrees` is unchanged.
* [ ] After `init-project`, `scripts/template/` doesn't exist.
* [ ] `just check-template` passes.

## Verification

* `bats tests/release-base-image.bats`
* `just check-template`
* The first real run is part of `tpl-034`.
