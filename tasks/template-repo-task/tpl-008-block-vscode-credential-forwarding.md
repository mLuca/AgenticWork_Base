---
id: "tpl-008"
title: "Block VS Code git credential forwarding into agent panes and document it (ADR-0010)"
status: completed
priority: high
dependencies: ["tpl-002"]
touches:
  - "scripts/herdr-start.sh"
  - "docs/adr/0010-vscode-credential-forwarding.md"
  - "docs/adr/README.md"
  - "docs/adr/0005-github-token-tiers-and-pin-automation.md"
  - "docs/adr/0008-outbound-network-egress-and-mitigations.md"
tags: ["template-maintenance", "security", "adr-0005", "adr-0008", "approved"]
verify:
  - type: bash
    run: "just check-template"
  - type: assert
    check: "Inside a pane started by just herdr-start, with GH_TOKEN/GITHUB_TOKEN removed, `git credential fill` for https://github.com returns no password while VS Code is still attached; ADR-0010 labels this in-container guard as soft and names the host-side settings (or not attaching VS Code) as the hard boundary"
completed_at: 2026-12-02
---

# Block VS Code Git Credential Forwarding into Agent Panes (ADR-0010)

## Reference

* `docs/adr/0005-github-token-tiers-and-pin-automation.md` (Tier 0: "the container holds no write credentials")
* `docs/adr/0002-github-cli-isolation.md` (no account-wide GitHub credentials in project containers)
* `docs/adr/0008-outbound-network-egress-and-mitigations.md` (prompt-injection threat model)

## Context & Scope

VS Code Dev Containers writes a git `credential.helper` into the container's `~/.gitconfig`. The helper forwards every credential request over IPC to VS Code on the host, which answers with the host's GitHub sign-in. That is usually an **account-wide** credential. A check in a live container (variable names only, no secret read) found that both the `herdr server` process and the `claude` Worker inherit the IPC handles the helper needs (`REMOTE_CONTAINERS_IPC`, `VSCODE_GIT_IPC_HANDLE`). The server inherits them because it is started from a VS Code terminal.

So, while VS Code is attached, an agent's `git push` most likely authenticates as the human, against any repository that account can write to. That silently breaks ADR-0005 Tier 0, and on GitHub Free private repos it lets an agent push to `main` (`--no-verify` skips the soft hook). It also breaks ADR-0002's project isolation. This has not been confirmed with a real push or by reading an actual credential.

In scope:
* `scripts/herdr-start.sh`:
  * Before starting `herdr server`, and in every `herdr pane run` command, unset `REMOTE_CONTAINERS_IPC`, `VSCODE_GIT_IPC_HANDLE`, `GIT_ASKPASS`, `SSH_ASKPASS`, `SSH_AUTH_SOCK`, and every `VSCODE_GIT_ASKPASS_*` variable, so agent panes cannot reach the forwarding even when the helper is configured. `SSH_AUTH_SOCK` is absent today and is included so that a later host SSH-agent forward is covered automatically.
  * If a Herdr server is **already running**, check its environment (`/proc/<pid>/environ`, names only) and refuse with "run `just herdr-stop` first" when any of those variables are present, because an existing server would keep leaking them into new panes.
  * Add a start-up self-test in the same sanitized environment that targets **forwarded or ambient host credentials only**: `printf 'protocol=https\nhost=github.com\n\n' | env -u GH_TOKEN -u GITHUB_TOKEN GH_CONFIG_DIR="$(mktemp -d)" GIT_TERMINAL_PROMPT=0 git credential fill` must not return a `password=` line. Removing the token variables and pointing `GH_CONFIG_DIR` at an empty directory keeps a legitimately configured Tier 1/2 `GH_TOKEN` (for example via `gh auth setup-git`) from failing the test. **Never print or log the output**: pipe it to `grep -q '^password='` and report only "credential forwarding blocked" or fail closed with an error.
* `docs/adr/0010-vscode-credential-forwarding.md` (status `Proposed` in this task's PR, `Accepted` on merge). It records the finding and states the soft/hard split explicitly, consistent with ADR-0005 and ADR-0008:
  * **Soft guard (in-container, this task):** unsetting the variables stops a *benign* agent from accidentally authenticating as the human. It does **not** stop a *prompt-injected* agent: VS Code's server processes and the agent panes run as the same UID (`dev`) in the same PID and `/tmp` namespace, so an agent can find the `/tmp/vscode-*` IPC sockets or read `/proc/<vscode-pid>/environ` to recover the handle.
  * **Hard boundary (host):** in VS Code **user** settings (the Dev Containers extension runs on the host and does not read `devcontainer.json` for this), set `"dev.containers.gitCredentialHelperConfigLocation": "none"` and `"git.terminalAuthentication": false` (which stops VS Code injecting `VSCODE_GIT_ASKPASS_*` into integrated terminals). `"dev.containers.copyGitConfig": false` is optional. The ADR must say plainly that, as of writing, it is **unverified** whether VS Code's IPC still answers a credential request issued directly to its socket once the helper is no longer configured. Until that is verified, the only certain boundary is **not attaching VS Code during autonomous runs** (attach with `docker exec … herdr` instead).
  * It amends the Tier 0 wording in ADR-0005 ("no write credentials" also requires that the forwarding be disabled on the host) and the threat model in ADR-0008 (a new path to account-wide credentials).
* Add the ADR-0010 entry to `docs/adr/README.md`, and add a "partially superseded by ADR-0010" status note to **both** ADR-0005 and ADR-0008 (status lines only, no body edits).

Out of scope:
* `README.md` and onboarding text: `tpl-006` documents the host setting in its README sync.
* `bats` coverage of the self-test: a follow-up for the `tpl-005` suite once both land.
* SSH agent forwarding: not currently present (`SSH_AUTH_SOCK` absent). If it ever appears, it needs the same treatment.

## Acceptance Criteria

- [ ] With VS Code attached and the helper still in `~/.gitconfig`, a pane started by `just herdr-start` has none of the listed variables (including `SSH_AUTH_SOCK`), and the self-test (with `GH_TOKEN` / `GITHUB_TOKEN` removed and an empty `GH_CONFIG_DIR`) yields no `password=` line.
- [ ] A container with a Tier 1/2 `GH_TOKEN` configured still passes the self-test.
- [ ] `just herdr-start` refuses to reuse an already-running Herdr server whose environment contains any of the listed variables.
- [ ] The self-test never writes credential material to the terminal, logs, or files.
- [ ] ADR-0010 exists, distinguishes the soft in-container guard from the hard host-side boundary (including the unverified direct-IPC caveat), is indexed in `docs/adr/README.md`, and both ADR-0005's and ADR-0008's status lines reference it.
- [ ] `shellcheck` and `just check-template` pass.

## Verification

```bash
just check-template
# Use plain shells for the panes: `herdr pane run` types into the pane, so bash only works in a shell, not in a claude/agy TUI.
just herdr-stop && just herdr-start shell shell   # must print "credential forwarding blocked"
herdr pane run "$WORKER_PANE_ID" 'env | grep -cE "^(REMOTE_CONTAINERS_IPC|VSCODE_GIT_IPC_HANDLE|GIT_ASKPASS|SSH_ASKPASS|SSH_AUTH_SOCK|VSCODE_GIT_ASKPASS)" || true'   # expect 0
```
