---
id: "tpl-022"
title: "Add just setup-github and tracked ruleset definitions; init-project deletes the template-only ones"
status: completed
priority: high
dependencies: ["tpl-016"]
touches:
  - ".github/rulesets/"
  - "scripts/setup-github.sh"
  - "tests/setup-github.bats"
  - "tests/init-project.bats"
  - "template.just"
  - "justfile"
  - "tasks/001-configure-project-toolchain.md"
tags: ["template-maintenance", "agent-prs", "github", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: bash
    run: "bats tests/setup-github.bats tests/init-project.bats"
completed_at: 2026-12-26
---

# `just setup-github` and Tracked Rulesets

## Spec Reference

* `docs/specs/0001-agent-published-prs.md` §4.2, §4.9, §5, §6, §7, §8
* `docs/adr/0012-agent-published-draft-prs.md` Decision 3
* `docs/adr/0007-template-project-split-and-init.md` (init-project delete-only pattern)

## Context & Scope

Rulesets and repository settings are not copied to repositories created from the template. This task adds the host-side command that applies them from tracked files.

In scope:
* `.github/rulesets/main.json`: name exactly `PRs for main`, target branch `refs/heads/main`, enforcement active, `bypass_actors: []`, rules `deletion`, `non_fast_forward`, `pull_request` (0 approvals) and `required_status_checks` with `Workflow & Tooling Checks` and `Completed tasks carry the approved tag`, each with `integration_id: 15368`.
* `.github/rulesets/template-main.json` (template only): a second `main` ruleset requiring `Base Image Pin & Version Checks` (`integration_id: 15368`).
* `.github/rulesets/template-base-image-tags.json` (template only): tag target `refs/tags/base-image/v*`, rules `update` and `deletion`, no bypass actors.
* `scripts/setup-github.sh` (bash, `git`, `gh` only; no local JSON parsing) and `justfile` recipe `setup-github *args` (`--dry-run`):
  * refuse when `AGENTIC_WORK_CONTAINER=1`;
  * resolve `owner/repo` with `gh repo view`; require admin rights, else stop before any write and name the login;
  * hardcoded `(file, name, target)` map; apply `template-*.json` only when `.agentic-template` exists;
  * list rulesets, then POST (`created`) or PUT by id (`applied`) with `gh api --input <file>`; never touch rulesets with other names;
  * read each back by id and check with `--jq` that it is active with empty `bypass_actors`, else fail;
  * PATCH `delete_branch_on_merge` unless already set;
  * warn about required check names (from the read-back) that never reported on `main`'s latest commit; skip this for not-yet-existing rulesets in `--dry-run`;
  * print the token instructions (permissions table, single repository, 90-day expiry, the `.env` `GH_TOKEN=` line, link to the fine-grained token page); never read or store a token;
  * `--dry-run`: print each existing ruleset (by id, projected with `--jq`) next to its file and the planned action; no write calls;
  * rulesets API 403 (private Free repo): still apply the repository setting, explain Tier 0, exit 3.
* `template.just` `init-project`: add `.github/rulesets/template-main.json`, `.github/rulesets/template-base-image-tags.json` and `docs/specs/0001-agent-published-prs.md` to the delete list (delete-only; keep `docs/specs/0000-template.md`, `docs/specs/README.md` and `main.json`).
* `tasks/001-configure-project-toolchain.md`: a human step after `just init-project`: run `just setup-github` on the host, create the token as printed, add it to `.env`.

Out of scope:
* Running it against the live repository: `tpl-023`.
* Docs beyond task `001`: `tpl-024`.

## Acceptance Criteria

* [ ] The three ruleset files exist, are valid JSON, match the script's map, and every required check name matches a job `name:` in `.github/workflows/`.
* [ ] `just setup-github` creates or applies by id, verifies the read-back, enables `delete_branch_on_merge`, warns on never-run checks, prints token instructions, and never handles a token.
* [ ] It refuses in the container and without admin rights; `--dry-run` makes no write calls; the 403 path exits 3; `template-*.json` is applied only with `.agentic-template`; other rulesets are untouched.
* [ ] `just init-project` deletes the template-only ruleset files and spec 0001, and keeps `main.json`, `docs/specs/0000-template.md` and `docs/specs/README.md`.
* [ ] Task `001` describes the step.
* [ ] `just check-template` passes.

## Verification

* `bats tests/setup-github.bats tests/init-project.bats` (with `tests/stub-gh.bash` from `tpl-016`)
* `just check-template`
