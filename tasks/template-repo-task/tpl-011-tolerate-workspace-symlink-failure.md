---
id: "tpl-011"
title: "Keep post-create going when the workspace cannot hold symlinks, with a loud warning and the remedy"
status: completed
priority: high
dependencies: ["tpl-010"]
touches:
  - "base-image/agent-container-init.sh"
  - "base-image/VERSION"
  - ".devcontainer/Dockerfile"
  - "tests/container-init.bats"
  - "explainer/"
  - "README.md"
tags: ["template-maintenance", "devcontainer", "windows", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-04
---

# Keep Post-Create Going When the Workspace Cannot Hold Symlinks

## Reference

* `base-image/agent-container-init.sh` ("Wiring workspace adapters", the `.claude/skills` link)
* `.devcontainer/post-create.sh` (step 1 runs `agent-container-init` under `set -euo pipefail`)
* `tests/container-init.bats` (existing `.claude/skills` cases)
* ADR-0004 (versioned base image; any change under `base-image/` bumps `VERSION`)

## Context & Scope

While verifying tpl-010, a devcontainer rebuild on the Windows host failed with `postCreateCommand ... failed with exit code 1`. VS Code then skipped every later user command. The cause:

```
ln: failed to create symbolic link '/workspaces/AgenticWork_Base/.claude/skills': Permission denied
```

The workspace is a Docker Desktop bind mount (virtiofs) of an NTFS folder. Windows lets normal users create symlinks only with **Developer Mode** on, and it was off: the `AppModelUnlock\AllowDevelopmentWithoutDevLicense` registry value was missing, and a native symlink created from Git Bash on the host failed too. Regular files on the mount work, and symlinks elsewhere in the container (`/tmp`, `$HOME`) work.

`agent-container-init` makes it worse. It first removes whatever is at `.claude/skills` when that is not a symlink, then runs `ln -sfn` and aborts under `set -e`. That aborts `post-create.sh` before its later steps (task validation, the git identity of tpl-010, the readiness summary), and the previous `.claude/skills` artifact is deleted for nothing. Without the link, Claude Code in the workspace does not see the repo skills in `.agents/skills`.

In scope:
* In `base-image/agent-container-init.sh`, do not let a failed workspace `.claude/skills` link abort the script:
  * If `.claude/skills` is already a symlink to `../.agents/skills`, leave it alone (no probe, no relink).
  * Otherwise check up front whether the workspace can hold a symlink, for example by creating a probe link in `.claude/`. Remove the probe unconditionally, whether the check passed or not.
  * Only replace an existing artifact once the probe succeeded, so a failure leaves it untouched.
  * Guard the final `ln -sfn` as well, so an unexpected error there still prints the warning instead of aborting `post-create.sh`.
* When the link cannot be created, print a **loud, multi-line WARNING** (to stderr, and easy to spot in the post-create log). It must:
  * say what failed: the `.claude/skills -> ../.agents/skills` link in the workspace;
  * explain why: the host filesystem does not allow symlinks, typically Windows without Developer Mode;
  * state the impact: Claude Code in this workspace will not load the repo skills from `.agents/skills`; everything else in the container works;
  * state the remedy: enable Windows Developer Mode (Settings → System → For developers → Developer Mode), or keep the clone in the WSL2 filesystem instead of NTFS, then rebuild the container or rerun `agent-container-init` (`bash .devcontainer/post-create.sh`).
* Keep a real failure loud elsewhere: only this workspace link is tolerated. The `$HOME` skill links, config seeding and Herdr integrations keep their current behavior.
* Bump `base-image/VERSION` and `BASE_IMAGE_TAG` in `.devcontainer/Dockerfile` (ADR-0004). Update the explainer for the new version so `check-explainer-drift` passes, and mention the warning and remedy where the README covers Windows hosts or post-create.
* Extend `tests/container-init.bats`. Simulate the failure with a **stubbed `ln`** on `PATH` that fails only when the link destination is under the test workspace and delegates to the real `ln` otherwise. Do not use a read-only `.claude/` (`chmod 0555`): there the artifact's `rm -rf` would fail too, so the test would pass even if the script skipped the probe. With the stub, the tests must show:
  * the script exits 0 and prints the warning with the remedy;
  * an existing `.claude/skills` artifact is preserved;
  * no probe link is left behind;
  * the `$HOME` skill links are still created.

  The existing success and artifact-replacement cases must keep passing, and an already-correct link must stay untouched.

Out of scope:
* Changing Windows settings for the user, or switching Docker Desktop's file-sharing backend.
* Replacing the symlink with a copy of `.agents/skills`, which would drift from the source.

## Acceptance Criteria

- [ ] With a workspace that cannot hold symlinks, `agent-container-init` exits 0, `post-create.sh` runs to the end, and the output contains a multi-line WARNING that names the failed link, the cause, the impact, and the remedy (Developer Mode or a WSL2 clone, then rebuild).
- [ ] An existing `.claude/skills` artifact is not deleted when the new link cannot be created.
- [ ] Where symlinks work, behavior is unchanged: the link is created, a plain-file artifact is replaced, and an already-correct link is left untouched. The `$HOME` skill links are created in both cases.
- [ ] `base-image/VERSION` and `BASE_IMAGE_TAG` are bumped, and `just check-template` passes (including the explainer drift check).

## Verification

```bash
bats tests/container-init.bats
just check-template
```

After merge, the human-gate task `tpl-012` builds the new base image, tags `base-image/v<VERSION>` at the merge commit (ADR-0007), rebuilds the devcontainer, and checks the fix live on the Windows host. That live check can only run once the new image exists, so it is not part of this task's `verify`.
