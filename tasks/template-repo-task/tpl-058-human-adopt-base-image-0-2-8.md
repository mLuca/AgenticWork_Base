---
id: "tpl-058"
title: "Human gate: build, tag, and adopt base image 0.2.8, and try just update-cli"
status: completed
priority: medium
dependencies: ["tpl-057"]
touches: []
tags: ["template-maintenance", "base-image", "human"]
verify:
  - type: assert
    check: "base-image/v0.2.8 on origin and the revision label of agentic-work-base:0.2.8 name the same commit; in the rebuilt devcontainer, the four CLIs have the versions in /etc/agentic-work/cli-versions, also after agy and claude ran for a while; just update-cli changes a version and back; codex 0.180.0 refuses git push and gh, forgets its context after /clear, and starts no app-server daemon"
completed_at: 2026-12-29
---

# Human Gate: Adopt Base Image `0.2.8`

## Reference

* `tasks/template-repo-task/tpl-057-base-image-0-2-8-fixed-cli-versions.md`
* `tasks/template-repo-task/tpl-034-human-adopt-base-image-0-2-6.md` (the live check of the deny rules)

## Context & Scope

On the host, after `tpl-057` is merged and with no task in flight:
1. Run `scripts/template/release-base-image.sh` and rebuild the devcontainer.
2. In the container, `just update-cli` shows the same version under "installed" and "image" for all four. Work with `claude` and `agy` for a while and look again: nothing changed. For Claude Code, this is the first real check; while planning, it didn't update even without the switch.
3. **Codex jumps from 0.172.0 to 0.180.0.** Start it with `just herdr-start claude codex`. It reaches its prompt without a dialog, refuses `git push --dry-run` and `gh pr view 1`, Herdr shows `working` and `idle` correctly, and `/clear` resets its context. `pgrep -fa app-server` finds nothing while Codex runs and after it ended. The daemon packages that older images left in the volume, `~/.codex/packages/app-server-daemon` (several hundred MB), are ignored; delete them.
4. `just update-cli agy 1.6.4`, restart `agy`: it works and stays at 1.6.4. Then go back to the image's version.
5. A Fast Lane fix from the host corrects the comment at the top of `.github/workflows/base-image.yml`, which still calls the installers unpinned.

## Acceptance Criteria

* [x] The `verify` block holds.
* [x] The comment in `base-image.yml` is right.
* [x] The result is in this task's worklog; anything that went wrong is a `FOLLOW-UP:`.
