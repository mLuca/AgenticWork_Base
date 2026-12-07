# ADR-0009: Scope Git Hooks with `includeIf` in the Image's System Gitconfig

* **Status:** Proposed (accepted when task `tpl-001` merges)
* **Date:** 2026-12-02
* **Supersedes (in part):** ADR-0004 §2 (hooks activated by `GIT_CONFIG_*` in `containerEnv`)

---

## Context

ADR-0004 §2 activates the tracked `.githooks/pre-push` guard by setting `GIT_CONFIG_COUNT/KEY_0/VALUE_0` (`core.hooksPath=.githooks`) in `.devcontainer/devcontainer.json`. That kept the bind-mounted host `.git/config` untouched, but the environment applies to **every** repository used in the container: any other repository cloned inside it (a dependency, a scratch clone) has its own hooks silently replaced by a relative `.githooks` path (review bug #16, `docs/reviews/2026-12-02-template-review.md`).

Moving the setting into a container gitconfig must not reopen ADR-0004's problems, and the file has to stay outside the agents' reach:

* `~/.gitconfig` is unsuitable. Dev Containers may copy the host `.gitconfig` over it, and agents can edit it (or delete the rule).
* The repository's own `.git/config` is the bind-mounted host file, which ADR-0004 keeps untouched.

## Decision

1. `base-image/Dockerfile` writes the hook setting into a root-owned file, `/etc/gitconfig-agentic-hooks` (`[core] hooksPath = .githooks`), and includes it from the **system** config `/etc/gitconfig` only for agent workspaces:
   ```ini
   [includeIf "gitdir:/workspaces/"]
       path = /etc/gitconfig-agentic-hooks
   [includeIf "gitdir:/tmp/herdr-review/"]
       path = /etc/gitconfig-agentic-hooks
   ```
   `/workspaces/` covers the bind-mounted project and its git worktrees (whose gitdir lives under the project's `.git/worktrees/`); `/tmp/herdr-review/` covers the Reviewer clones created by `scripts/herdr-start.sh`.
2. `.devcontainer/devcontainer.json` no longer sets any `GIT_CONFIG_*` variable, and no script writes `core.hooksPath` into a repository's `.git/config`.
3. The `base-image.yml` CI job asserts the rules exist, that `core.hooksPath` resolves to `.githooks` for repositories under both prefixes, and that it is unset for a repository under `/home/dev/`.

## Alternatives Considered

1. **Keep `GIT_CONFIG_*` and document the side effect:** Rejected because the side effect silently disables other repositories' hooks.
2. **`includeIf` in `~/.gitconfig` written by `agent-container-init`:** Rejected because the Dev Containers host-gitconfig copy can overwrite it and agents can edit it.
3. **`git config core.hooksPath` in each repository:** Rejected for the reasons in ADR-0004 (writes the host `.git/config`, so the hook fires on host pushes).

## Consequences

* **Positive:** Repositories outside the agent workspaces keep their own hooks. The rule lives in a root-owned file that agents cannot change at runtime (no `sudo`) and that Dev Containers never overwrite. The host `.git/config` stays untouched.
* **Negative / Tradeoffs:** The rule is baked into the image, so changing the scoped paths needs a base-image version bump. A project that mounts its workspace somewhere other than `/workspaces/` loses the guard. The hook stays a **soft** guard, as ADR-0004 and ADR-0005 state: `git push --no-verify` or `git -c core.hooksPath=... push` still bypasses it, and credentials remain the hard boundary.
* **Follow-up / Doc Impact:** `AGENTS.md`, `README.md`, and `.githooks/pre-push` describe the new mechanism. `explainer/index.html` still mentions `GIT_CONFIG_*` and UID 1001; that sync belongs to `tpl-006`.

## Update (2026-12-07, tpl-015): system `safe.directory` for agent workspaces

This update adds to the decisions above without changing them.

* **Problem:** On a Windows host the bind-mounted workspace reports every file as owned by `root`, so git refuses it for `dev` with `detected dubious ownership`. `agent-container-init` wrote `safe.directory` into `~/.gitconfig` during post-create, but VS Code Dev Containers copies the host `~/.gitconfig` over that file about a second later, and the entry is lost. `~/.config/git/config` is no alternative: `.devcontainer/git-identity.sh` rewrites it to hold only the identity (ADR-0011).
* **Change:** `base-image/Dockerfile` (from base image `0.2.4`) adds a **top-level** `safe.directory = /workspaces/*` to `/etc/gitconfig`. It rests on the same argument as Decision 1: the system config is root-owned, agents cannot edit it at runtime, and Dev Containers never replace it (VS Code only adds keys such as `credential.helper` there, ADR-0010). It cannot sit behind an `includeIf`, because git ignores `safe.directory` in included config. Git 2.46+ reads a trailing `/*` as a recursive path prefix, so it covers `/workspaces/<project>` and `/workspaces/<project>/.worktrees/<name>`; the build fails on an older git. `agent-container-init` keeps its global entry only as a fallback for older base images and for workspaces outside `/workspaces/`, and skips it when the system config already covers the workspace.
* **Trust implication:** Every repository under `/workspaces/` passes git's ownership check, whoever owns it. This matches how the bind-mounted workspace is already trusted: its tracked `.githooks/` run there under Decision 1. A bare `*` is deliberately not used, so repositories elsewhere in the container (for example under `/tmp/` or `/home/dev/`) keep the check; `base-image.yml` asserts both sides as `dev` with an empty `HOME`.
