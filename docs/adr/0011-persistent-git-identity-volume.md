# ADR-0011: Persistent Per-Project Git Identity on a Named Volume at `~/.config/git`

* **Status:** Accepted (2026-12-04, with task `tpl-010`)
* **Date:** 2026-12-04
* **Related:** ADR-0002 (per-project isolation), ADR-0006 Decision 6 (handoff/verdict helpers), ADR-0009 (system gitconfig), ADR-0010 Decision 2 (`copyGitConfig: false`, attach with `docker exec`)

---

## Context

`just handoff` and `just record-verdict` commit inside the devcontainer, so `dev` needs a git `user.name` and `user.email`. The image has none. VS Code's Dev Containers extension copies the host `~/.gitconfig` into the container, but ADR-0010 recommends turning that off (`dev.containers.copyGitConfig: false`, because a host gitconfig can carry credential helpers), and attaching with `docker exec` instead of VS Code copies nothing. During tpl-004 the identity had to be passed as `GIT_*` variables per command, and then written to `/home/dev/.gitconfig` by hand, which a rebuild loses.

The mechanism must carry **no credentials** (ADR-0010), must not modify the bind-mounted host `.git/config` (ADR-0004/0009), and must keep working without VS Code.

## Decision

1. **A per-project named volume `agenticwork-git-identity-${devcontainerId}` is mounted at `/home/dev/.config/git`** (`.devcontainer/devcontainer.json`). Git reads `~/.config/git/config` (the XDG location) as global config, **in addition to** `~/.gitconfig`. So the identity survives rebuilds, needs no VS Code, and a `~/.gitconfig` that VS Code copies in can still override it at run time without overwriting it. `.devcontainer/Dockerfile` creates the mount point as `dev` before any `USER root` line, so the new volume inherits `dev` ownership.
2. **`.devcontainer/git-identity.sh`, run by `post-create.sh`, keeps the volume identity-only.** On each container creation it rewrites `~/.config/git/config` to hold only `user.name` and `user.email`, so nothing else written there (a `credential.helper`, `core.fsmonitor`, `core.hooksPath`, aliases, a signing key) outlives a rebuild. When the volume has no identity yet, it seeds one from a VS Code-copied `~/.gitconfig` (identity keys only). When no complete identity exists, it prints the one-time setup commands and does **not** fail container creation:
   ```bash
   git config --file ~/.config/git/config user.name "Your Name"
   git config --file ~/.config/git/config user.email "you@example.com"
   ```
3. **`scripts/task-workflow.sh` checks both identities before changing anything.** `handoff` and `record-verdict` run `git var GIT_AUTHOR_IDENT` and `git var GIT_COMMITTER_IDENT` before the gate and before any `taskmd set` or `taskmd worklog`. If either fails, the recipe stops with the setup commands, and task status, tags and worklog are untouched. Checking both means a `GIT_COMMITTER_*`-only environment cannot pass.

## Alternatives Considered

1. **Identity variables in the optional project `.env`:** Rejected as the default. `.env` reaches the container only through `runArgs --env-file`, which is commented out because `docker run` fails when the gitignored `.env` is missing, so fresh clones have none. It would also put the identity next to `GH_TOKEN` in the one file that carries a credential.
2. **`containerEnv` from `${localEnv:GIT_AUTHOR_NAME}` and similar host variables:** Rejected. When a host variable is unset, the container gets an empty value and git rejects the empty ident. Few hosts, Windows especially, set these variables, and the values would be fixed at container creation.
3. **`GIT_CONFIG_GLOBAL` pointing at a file on a volume:** Rejected. It replaces `~/.gitconfig` entirely, so a user who keeps `copyGitConfig` on would silently lose the rest of the copied config. The XDG file is read in addition to `~/.gitconfig` and needs no environment variable.
4. **Keep the identity in `~/.gitconfig` and document setting it after every rebuild:** Rejected. That is the manual step this task removes.

## Consequences

* **Positive:** Commits and the lifecycle recipes work after a rebuild with `copyGitConfig` off or with a `docker exec` attach, after a one-time setup per project, which mirrors the CLI logins. A missing identity fails fast and leaves no half-done handoff.
* **Negative / Tradeoffs:** One more per-project volume, plus a one-time `git config` per project when VS Code does not seed it. Any other git preference written to `~/.config/git/config` is deliberately dropped at the next container creation; keep such preferences in `~/.gitconfig` (lost on rebuild) or in the project.
* **Residual:** Between rebuilds, an agent can still change the identity or add keys to the volume file, which then apply inside the container until the next creation rewrites it. This adds no host path: the host never reads this file. The identity itself is not a secret.
* **Follow-up / Doc Impact:** `README.md` Quick Start documents the setup next to the ADR-0010 host settings; the explainer counts five per-project volumes.

## Update (2026-12-29, tpl-053): the base image creates the mount point

From base image `0.2.7` on, `base-image/Dockerfile` creates `/home/dev/.config/git` with the other mount points, instead of `.devcontainer/Dockerfile` (Decision 1). In a derived project that put `USER root` above the old line, the folder, and so the new volume, belonged to root. The old line does no harm in projects that still have it.
