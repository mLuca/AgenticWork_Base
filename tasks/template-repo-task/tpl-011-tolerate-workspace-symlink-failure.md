---
id: "tpl-011"
title: "Keep post-create going when the workspace cannot hold symlinks, with a loud warning and the remedy"
status: pending
priority: high
dependencies: ["tpl-010"]
touches:
  - "base-image/agent-container-init.sh"
  - "base-image/VERSION"
  - ".devcontainer/Dockerfile"
  - "tests/container-init.bats"
  - "explainer/"
  - "README.md"
tags: ["template-maintenance", "devcontainer", "windows"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "On a Windows host without Developer Mode, rebuilding the devcontainer completes postCreateCommand (exit 0), the post-create output shows the symlink WARNING with the remedy, and git-identity.sh still runs afterwards"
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
* In `base-image/agent-container-init.sh`, do not let a failed workspace `.claude/skills` link abort the script. Check up front whether the workspace can hold a symlink (for example, create and remove a probe link in `.claude/`), and only replace an existing artifact when it can, so a failure leaves it untouched.
* When the link cannot be created, print a **loud, multi-line WARNING** (to stderr, and easy to spot in the post-create log). It must:
  * say what failed: the `.claude/skills -> ../.agents/skills` link in the workspace;
  * explain why: the host filesystem does not allow symlinks, typically Windows without Developer Mode;
  * state the impact: Claude Code in this workspace will not load the repo skills from `.agents/skills`; everything else in the container works;
  * state the remedy: enable Windows Developer Mode (Settings → System → For developers → Developer Mode), or keep the clone in the WSL2 filesystem instead of NTFS, then rebuild the container or rerun `agent-container-init` (`bash .devcontainer/post-create.sh`).
* Keep a real failure loud elsewhere: only this workspace link is tolerated. The `$HOME` skill links, config seeding and Herdr integrations keep their current behavior.
* Bump `base-image/VERSION` and `BASE_IMAGE_TAG` in `.devcontainer/Dockerfile` (ADR-0004). Update the explainer for the new version so `check-explainer-drift` passes, and mention the warning and remedy where the README covers Windows hosts or post-create.
* Extend `tests/container-init.bats`: a workspace where the link cannot be created (for example, a non-writable `.claude/` or a stubbed `ln`) must exit 0, print the warning with the remedy, and leave an existing artifact in place. The existing success and artifact-replacement cases must keep passing.

Out of scope:
* Changing Windows settings for the user, or switching Docker Desktop's file-sharing backend.
* Replacing the symlink with a copy of `.agents/skills`, which would drift from the source.

## Acceptance Criteria

- [ ] With a workspace that cannot hold symlinks, `agent-container-init` exits 0, `post-create.sh` runs to the end, and the output contains a multi-line WARNING that names the failed link, the cause, the impact, and the remedy (Developer Mode or a WSL2 clone, then rebuild).
- [ ] An existing `.claude/skills` artifact is not deleted when the new link cannot be created.
- [ ] Where symlinks work, behavior is unchanged: the link is created, and a plain-file artifact is replaced.
- [ ] `base-image/VERSION` and `BASE_IMAGE_TAG` are bumped, and `just check-template` passes (including the explainer drift check).

## Verification

```bash
bats tests/container-init.bats
just check-template
```

After merge, the human rebuilds the base image at the new version (as in tpl-007) and the devcontainer, then checks the `assert` above.
