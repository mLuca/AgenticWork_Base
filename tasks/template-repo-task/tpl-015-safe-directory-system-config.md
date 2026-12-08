---
id: "tpl-015"
title: "Register agent workspaces as git safe.directory in the image's /etc/gitconfig, so VS Code cannot wipe it"
status: completed
priority: high
dependencies: ["tpl-013"]
touches:
  - "base-image/Dockerfile"
  - "base-image/agent-container-init.sh"
  - "base-image/VERSION"
  - ".devcontainer/Dockerfile"
  - ".github/workflows/base-image.yml"
  - "tests/container-init.bats"
  - "explainer/"
  - "docs/adr/0009-system-gitconfig-scoped-hooks.md"
tags: ["template-maintenance", "base-image", "devcontainer", "git", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "In a container built from the new image, `git config --system --get-all safe.directory` lists `/workspaces/*` (top level, not behind an includeIf); as `dev` with an empty HOME, a root-owned repository under /workspaces/ (including a nested .worktrees/<name> path) works, and a root-owned repository outside /workspaces/ still fails with dubious ownership"
completed_at: 2026-12-08
---

# Register Agent Workspaces as `safe.directory` in `/etc/gitconfig`

## Reference

* `base-image/agent-container-init.sh` ("Allow git operations cleanly inside mounted workspaces")
* `base-image/Dockerfile` step 10 (`/etc/gitconfig` `includeIf` rules for `.githooks`, ADR-0009)
* `docs/adr/0009-system-gitconfig-scoped-hooks.md` (system config is root-owned, so agents cannot edit it)
* `docs/adr/0010-vscode-credential-forwarding.md` (VS Code adds `credential.helper` to `/etc/gitconfig`; host setting `dev.containers.copyGitConfig`)
* `docs/adr/0011-persistent-git-identity-volume.md` (`~/.config/git/config` holds only the identity)
* `tasks/template-repo-task/tpl-011-tolerate-workspace-symlink-failure.md` (the same Windows bind-mount ownership cause)

## Context & Scope

On a Windows host the workspace is a Docker Desktop bind mount that reports every file as owned by `root` (uid 0), while the container user is `dev` (uid 1000). Git therefore refuses the repository with `fatal: detected dubious ownership` unless `safe.directory` allows it.

`agent-container-init` adds the entry to the **global** config (`~/.gitconfig`) during `postCreateCommand`. Observed on 2026-12-07 in a fresh container: VS Code Dev Containers copies the host `~/.gitconfig` into the container about a second **after** post-create and replaces the file, so the entry is lost. `git fetch`, `git status` and `git worktree list` then fail, and `just herdr-start` hits the same error. The Worker/Reviewer setup breaks on every fresh container, in the main checkout and in its worktrees.

The entry cannot move to `~/.config/git/config` either: `.devcontainer/git-identity.sh` rewrites that file on every post-create to hold only `user.name` and `user.email` (ADR-0011, by design).

`/etc/gitconfig` is the right home, as for the hook `includeIf` rules of ADR-0009. VS Code does modify it (it adds `credential.helper` there with `git config --system`, ADR-0010), but it edits keys instead of replacing the file, so a `safe.directory` entry survives.

In scope:
* In `base-image/Dockerfile`, next to the `includeIf` step, add a **top-level** system entry: `git config --system --add safe.directory '/workspaces/*'`. It must not sit behind an `includeIf "gitdir:..."` (git does not honour `safe.directory` there). Git 2.46+ treats a trailing `/*` as a recursive prefix match, so it covers `/workspaces/<project>` and `/workspaces/<project>/.worktrees/<name>`; check the image's `git --version` and fail the build or smoke test if it is older. Do **not** use a bare `*`: other repositories in the container must keep the ownership check. Keep `git config --system --list --show-origin` in the build log.
* `agent-container-init.sh`: keep the global `safe.directory` write as a fallback for derived projects on an older base image, but skip it when a system entry already covers the workspace, so `~/.gitconfig` gets no duplicate. The skip check cannot use the current `grep -Fxq` exact match: a value ending in `/*` must be matched as a path prefix (`/workspaces/*` covers `/workspaces/foo` and `/workspaces/foo/bar`, but not `/workspaces-other/foo`); an exact value still matches only itself. Keep it idempotent.
* Bump `base-image/VERSION` and `ARG BASE_IMAGE_TAG` in `.devcontainer/Dockerfile` to `0.2.4` (the next version after `tpl-013`'s `0.2.3`), and update the version in `explainer/index.html` (the drift check enforces it).
* Tests:
  * `tests/container-init.bats`: the init adds no global entry when a system entry covers the workspace (exact and `/*` forms), still adds one when none does, and is not fooled by a sibling prefix (`/workspaces-other`). Point the tests at a temp system file with `GIT_CONFIG_SYSTEM=<file>` and `unset GIT_CONFIG_NOSYSTEM`, so they never read or write the real `/etc/gitconfig`.
  * `.github/workflows/base-image.yml`: the existing smoke test runs as `dev` without `sudo`, so it cannot create a root-owned fixture. Add a step that runs the container with `--user root`, creates root-owned repositories with `git init`, and then runs the checks as `dev` (for example `su -s /bin/bash dev -c '...'` with an empty `HOME`):
    * positive: `/workspaces/proj` and `/workspaces/proj/.worktrees/wt` both pass `git -C <dir> status`. Create the worktree with `git worktree add` (after one initial commit in `proj`), not a nested `git init`, so the test also exercises git's ownership check through the worktree's `.git` file and `commondir`;
    * negative: a root-owned repository outside `/workspaces/` (for example under `/tmp/`) still fails with `dubious ownership`.
* ADR-0009 is append-only: add a dated "Update (2026-12-xx, tpl-015)" section at the end, without changing its decisions or the text above it. State that system `safe.directory` rests on the same root-owned-config argument, and the trust implication: every repository under `/workspaces/` passes the ownership check, which matches how the bind-mounted workspace is already trusted for hooks. (ADR-0009's status line still reads `Proposed (accepted when task tpl-001 merges)`; do not change it here, see Out of scope.)

Out of scope:
* Host-side VS Code settings (ADR-0010 Decision 2: `dev.containers.gitCredentialHelperConfigLocation: "none"`, `git.terminalAuthentication: false`, optional `dev.containers.copyGitConfig: false`). They are the human's to set; with `copyGitConfig: false` the `~/.gitconfig` overwrite stops entirely.
* The identity-seeding race. `git-identity.sh` runs in post-create, before VS Code's `~/.gitconfig` copy arrives, so first-create seeding from the host identity can find nothing and only warn. This is not fixed here: ADR-0010 recommends turning `copyGitConfig` off anyway, and ADR-0011's one-time manual identity setup is the supported path. Moving the script to `postAttachCommand` would be a separate decision.
* Flipping the `Proposed` status lines of ADR-0009, ADR-0010 and ADR-0011 to `Accepted` (their tasks merged): a separate docs chore.
* Building or tagging the image: `tpl-014` (human gate) builds `0.2.4` after this task merges.

## Acceptance Criteria

- [ ] `git config --system --get-all safe.directory` in the built image contains `/workspaces/*` at top level and no bare `*`, and the image's git is 2.46 or newer.
- [ ] As `dev` with an empty `HOME` (simulating VS Code's `~/.gitconfig` overwrite), root-owned repositories at `/workspaces/proj` and `/workspaces/proj/.worktrees/wt` work, and a root-owned repository outside `/workspaces/` still fails with `dubious ownership` (both asserted in `base-image.yml`).
- [ ] `agent-container-init` stays idempotent, adds no global duplicate when a system entry covers the workspace, and treats `/*` values as path prefixes without matching sibling prefixes; covered by `bats` with `GIT_CONFIG_SYSTEM`.
- [ ] ADR-0009 has an appended, dated update note; its earlier text is unchanged.
- [ ] `base-image/VERSION`, `BASE_IMAGE_TAG` and `explainer/index.html` agree on `0.2.4`, and `just check-template` passes.

## Verification

```bash
just check-template
git config --system --get-all safe.directory   # inside a container built from the new image
HOME=$(mktemp -d) git -C /workspaces/AgenticWork_Base status -s
```
