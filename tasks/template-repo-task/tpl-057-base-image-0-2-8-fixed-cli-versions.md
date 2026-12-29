---
id: "tpl-057"
title: "Base image 0.2.8: fixed versions of claude, codex, agy and herdr, no updates on their own, no Codex daemon"
status: completed
priority: medium
dependencies: ["tpl-054", "tpl-056"]
touches:
  - "base-image/"
  - ".devcontainer/Dockerfile"
  - ".github/dependabot.yml"
  - "scripts/render-guards.sh"
  - "tests/render-guards.bats"
  - "docs/adr/0003-strict-isolation-and-hardening.md"
  - "docs/adr/0010-vscode-credential-forwarding.md"
  - "README.md"
  - "explainer/index.html"
tags: ["template-maintenance", "base-image", "approved"]
verify:
  - type: bash
    run: "just check-template"
completed_at: 2026-12-29
---

# Base Image `0.2.8`: Fixed CLI Versions

## Reference

* `docs/adr/0003-strict-isolation-and-hardening.md` records the unpinned vendor installers as a tradeoff
* `tasks/template-repo-task/tpl-056-update-cli-in-the-running-container.md`

## Context & Scope

Only `codex` has a fixed version. The other three get whatever their installers deliver when the image is built: `agy` went from 1.6.4 to 1.6.5 between the images 0.2.6 and 0.2.7 without a change in the repository. In a running container, `agy`, Claude Code and a background part of Codex also update themselves. So the same image version can behave differently.

`tpl-054` comes first: the release script tags the commit that last changed `base-image/VERSION`, so raising it earlier would skip the tag for 0.2.7.

In scope:
1. **Fixed versions as `ARG`s**, the latest ones on 2026-12-29:

   | CLI | Version | How | SHA-256 amd64 / arm64 |
   | :--- | :--- | :--- | :--- |
   | `claude` | 2.1.358 | `curl -fsSL https://claude.ai/install.sh \| bash -s <version>`; it checks the download against Anthropic's manifest | not needed |
   | `codex` | 0.180.0 (now 0.172.0) | `npm`, as today | not needed |
   | `agy` | 1.6.5 | `https://github.com/google-antigravity/antigravity-cli/releases/download/<version>/agy_cli_linux_{x64,arm64}.tar.gz`; the program inside is named `antigravity` | `308f1921e3148e6bd0a3414c033b2e131eca530016c633bb3a0283c7c2d5130b` / `d6e8f61839a3a4a6fa9e81c2c2621dca02949173f1fa6bc5676f89b8b65abd77` |
   | `herdr` | 0.9.5 | `https://github.com/herdrdev/herdr/releases/download/v<version>/herdr-linux-{x86_64,aarch64}` | `14d9e8bc8b4a9e0118d77c32266f76d461f09b40342eb23752960bd89f59929d` / `17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c` |

   The vendors' installers for `agy` and `herdr` always take the latest version, so those two are downloaded directly. Tested on amd64: both files are identical to what the installers put into image 0.2.7. All four stay in the places they have today, because `dev` must be able to replace them.
2. **No updates on their own**, as `ENV` in the image. Every shell and pane has them, and no settings file in a volume can lag behind:
   * `DISABLE_AUTOUPDATER=1` for Claude Code. `claude install` and `claude update` still work.
   * `AGY_CLI_DISABLE_AUTO_UPDATE=true` for `agy`. The value must be `true`. Tested: without it, 1.6.4 replaced itself with 1.6.5 within a minute; with it, it stayed.
   * `herdr` only reports new versions and waits for `herdr update`.
3. **No Codex daemon.** `codex` starts a detached `app-server` daemon that does the agent's work and keeps running after the CLI ends. It updates itself every hour, inside the `~/.codex` volume, so it also survives a rebuild. Seen live on 2026-12-29: the pinned CLI was 0.172.0, the daemon behind it 0.180.0. According to OpenAI's [README](https://github.com/openai/codex/blob/main/codex-rs/app-server-daemon/README.md):
   * An update ends running work after 60 seconds. A Reviewer's gate takes longer.
   * All sessions share the environment of the first one. If someone starts `codex` in a VS Code terminal and then `just herdr-start`, the Codex pane works with that terminal's variables: without `WORKER_PANE_ID` and with the forwarding variables that ADR-0010 removes. With two Codex panes, both get the first one's `HERDR_PANE_ID`.

   So `/etc/codex/requirements.toml` gets a `[features]` table with `daemon_auto_start = false` and `daemon_updates = false`:
   * Tested with 0.172.0 and 0.180.0: without the first line, two processes start and stay behind. With it, none starts, also if a daemon package is already in the volume, and `codex features enable daemon_auto_start` doesn't bring it back. 0.180.0 starts the daemon only when someone is logged in (a dummy API key is enough), so a test without a login proves nothing.
   * With the second line, 0.180.0 also refuses `codex app-server daemon update`. 0.172.0 accepts the key.
   * `scripts/render-guards.sh` generates the file, so the lines belong in its `codex-requirements` branch. A comment in the generated file names ADR-0010 and says that this is a guard, not a preference about updates.
4. **The build fails if a version is wrong**, for example because an installer ignored it: it compares each `--version` with its `ARG`, then writes `/etc/agentic-work/cli-versions` (root-owned, one `<cli> <version>` per line) for `just update-cli`.
5. **Docs:** update notes in ADR-0003 and, about the daemon's environment, in ADR-0010, the list of hand-bumped pins in `README.md` and `.github/dependabot.yml`, and every place in `base-image/Dockerfile` (its header and section 12), `README.md` and `explainer/index.html` that calls the vendor installers unpinned or suggests `--force` to pick up newer ones. Say that updates, security fixes included, now arrive only when someone raises a version; `just update-cli` shows what is new.
6. `base-image/VERSION`, `BASE_IMAGE_TAG` and the mentions of the version, as the gate requires.

Out of scope:
* Herdr's `manifest_check`: it loads new rules for recognizing the agents' state from herdr.dev. They keep up with new CLI versions, so they stay on. ADR-0003's note mentions it.
* The comment at the top of `.github/workflows/base-image.yml`, which calls the installers unpinned. The agents' token can't change workflows, so it is part of `tpl-058`.
* Building, tagging and adopting the image: `tpl-058`.

## Acceptance Criteria

* [ ] The built image has exactly the four versions above, on amd64 and arm64 (CI builds amd64; for arm64, check the file names and checksums).
* [ ] A wrong checksum or version stops the build.
* [ ] Both variables are set in the image, and `/etc/agentic-work/cli-versions` matches the `ARG`s.
* [ ] `codex features list` accepts `/etc/codex/requirements.toml` with the new version (the build already checks it) and shows `daemon_auto_start` as `false`, also if the user's `config.toml` enables it. The build stops otherwise.
* [ ] The deny rules in the generated file are unchanged, and `tests/render-guards.bats` covers the new lines and the comment.
* [ ] No test compares the *installed* CLIs with the `ARG`s: `just update-cli` may have changed them in the container where the gate runs.
* [ ] `just check-template` passes, and so does the image build in CI.

## Verification

* `just check-template`
* The image build in CI
