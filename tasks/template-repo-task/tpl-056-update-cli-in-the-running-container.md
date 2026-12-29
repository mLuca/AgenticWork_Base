---
id: "tpl-056"
title: "just update-cli tries another version of an agent CLI or Herdr in the running container"
status: completed
priority: medium
dependencies: []
touches:
  - "justfile"
  - "scripts/update-cli.sh"
  - "tests/update-cli.bats"
  - "tests/init-project.bats"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "base-image", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-29
---

# Try CLI Versions in the Running Container

## Reference

* `tasks/template-repo-task/tpl-057-base-image-0-2-8-fixed-cli-versions.md` fixes the versions in the image. This task is the way to try others without a new image.

## Context & Scope

The human wants to test a new version of `claude`, `codex`, `agy` or `herdr` without building an image first. The change stays inside the container: it survives a restart, and the next rebuild of the devcontainer brings back the image's versions.

**Tested** on 2026-12-29 as `dev` in containers of image 0.2.7, with `no-new-privileges` and the update switches of `tpl-057` set:

| CLI | Another version | Latest version |
| :--- | :--- | :--- |
| `claude` | `claude install <version>` (down to 2.1.352 and back) | `https://downloads.claude.ai/claude-code-releases/latest` |
| `codex` | `npm install -g --prefix <folder> @openai/codex@<version>` with a folder of its own, `~/.local/share/agentic-cli/codex/<version>`, and a link to its `bin/codex` in `~/.local/bin` (0.180.0). That comes first in `PATH`, so it hides the image's copy in `/usr/bin`, which `dev` can't write. `codex update` fails for that reason | `npm view @openai/codex version` |
| `agy` | release `<version>` of `google-antigravity/antigravity-cli` on GitHub, file `agy_cli_linux_x64.tar.gz` or `agy_cli_linux_arm64.tar.gz`, which holds one program named `antigravity` (1.6.4) | GitHub's `releases/latest` |
| `herdr` | release `v<version>` of `herdrdev/herdr` on GitHub, file `herdr-linux-x86_64` or `herdr-linux-aarch64` (0.9.4) | `https://herdr.dev/latest.json` |

GitHub's API returns the SHA-256 of each release file (`digest`).

On image 0.2.7, another `codex` version changes only the CLI: a background daemon with its own version does the agent's work. `tpl-057` turns it off. Until then, the recipe says so when it changes `codex` and such a daemon runs. From 0.2.8 on there is none, so restarting the CLI is enough.

In scope:
* **`just update-cli <claude|codex|agy|herdr> [<version>]`** installs that version, `latest` by default, and prints the version before and after. Older versions work too, which is the way back.
* **`just update-cli`** without arguments changes nothing and lists for each CLI the installed version, the image's version and the latest one. The image's versions are in `/etc/agentic-work/cli-versions`, which `tpl-057` adds, with one `<cli> <version>` per line. Without that file, or if a server can't be reached, the column shows `unknown`.
* **A failed update leaves the working version in place.** Nothing in `~/.local/bin` changes before the new program has shown the expected `--version`:
  * `agy`, `herdr`: download to a temporary folder next to the target, compare the checksum, run the program there, then rename it over the old one. A rename doesn't disturb a running program.
  * `codex`: install into a temporary folder, run it there, move the folder to its place, then replace the link by renaming. The installation still works after the move (tested).
  * `claude`: `claude install` does this itself. With an unknown version, without network and when it was interrupted, its link still named the old version (tested). Compare the version afterwards, and set the link back if it differs.
* **Nothing goes into a mounted volume** (`~/.claude`, `~/.codex`, `~/.gemini`), as `base-image.yml` checks for the image: it would survive a rebuild and hide the image's version.
* **`herdr` only without a running server.** Otherwise it refuses and names `just herdr-stop`: the server keeps its old version, and the Workers' `herdr agent` calls would come from the new one. 0.9.0 to 0.9.4 could still talk to a 0.9.5 server (tested), but only because they share a protocol. `herdr status server` exits with 0 in both cases, so read its `status:` line, and treat an unreadable answer as running.
* **It says what to restart.** A running agent keeps its old version until its pane's CLI is restarted; for `herdr`, that is `just herdr-start`. After a change of `herdr`, it also runs `herdr integration install` for the three CLIs, as `agent-container-init` does.
* It refuses to run outside the container (`AGENTIC_WORK_CONTAINER`), and rejects a version that isn't `latest` or `X.Y.Z`, before the value reaches a URL or an installer. What a server returns as `latest` is checked the same way.
* **`README.md`** describes trying a version, going back, and adopting it by changing the image. The `explainer` lists the recipe and the script. Both say that the human decides about updates; no other recipe or skill calls it.

Out of scope:
* Updating anything automatically or on a schedule, and pinning versions per project.
* `just`, `taskmd` and the other pinned tools.

## Acceptance Criteria

* [ ] For each of the four, a given version and `latest` install the right file for amd64 and arm64.
* [ ] A failed download, a wrong checksum, a program that doesn't start and one that reports another version leave the old version in place, exit 1 and say so. This holds for each of the four.
* [ ] `herdr` is refused while a server runs, or if its status can't be read; the other three aren't.
* [ ] No installed program resolves into `~/.claude`, `~/.codex` or `~/.gemini`.
* [ ] Without network, the list still shows the installed and the image's versions. Without `/etc/agentic-work/cli-versions` (image 0.2.7), it still shows the rest. Both exit 0.
* [ ] An unknown CLI, a malformed version and a run outside the container exit with an error before anything is downloaded.
* [ ] The tests use stubs and need no network. They never touch the real CLIs of the container they run in.
* [ ] Derived projects keep the script: `tests/init-project.bats` checks for `scripts/update-cli.sh`.
* [ ] `just check-template` passes.

## Verification

* `bats tests/update-cli.bats tests/init-project.bats`
* `just check-template`
* Don't change the CLIs of the live container; the human tries that in `tpl-058`.
