# ADR-0010: Block VS Code Git Credential Forwarding into Agent Panes

* **Status:** Accepted (2026-12-02, with task `tpl-008`)
* **Date:** 2026-12-02
* **Amends:** ADR-0005 (Tier 0 "no write credentials") and ADR-0008 (threat model)

---

## Context

VS Code Dev Containers configures a git `credential.helper` inside the container. (In this container it was found in the system config `/etc/gitconfig`, with the `~/.gitconfig` copy as the other documented location.) The helper forwards every credential request over IPC to VS Code on the host, which answers with the host's GitHub sign-in. That sign-in is usually an **account-wide** credential.

A check in a live container read variable **names only** and never a credential. It found that the `herdr server` process, and therefore every agent pane it spawns, inherits the handles the helper and VS Code's askpass need: `REMOTE_CONTAINERS_IPC`, `VSCODE_GIT_IPC_HANDLE`, `GIT_ASKPASS`, and `VSCODE_GIT_ASKPASS_*`. The server inherits them because `just herdr-start` is usually run from a VS Code integrated terminal.

So, while VS Code is attached, an agent's `git push` most likely authenticates as the human, against any repository that account can write to. That has not been confirmed with a real push or by reading a credential. If it holds, it:

* breaks ADR-0005 Tier 0 ("the container holds no write credentials");
* on GitHub Free private repositories, lets an agent push to `main`, since `--no-verify` skips the soft `pre-push` hook;
* breaks ADR-0002's per-project isolation, because the credential is not scoped to this repository.

## Decision

1. **Soft guard (in-container), implemented in `scripts/herdr-start.sh`:**
   * The Herdr server is started with `REMOTE_CONTAINERS_IPC`, `VSCODE_GIT_IPC_HANDLE`, `VSCODE_IPC_HOOK_CLI` (added by `tpl-009`, see "Finding: the `code` CLI channel" below), `GIT_ASKPASS`, `SSH_ASKPASS`, `SSH_AUTH_SOCK`, and every `VSCODE_GIT_ASKPASS_*` variable removed. Every `herdr pane run` command unsets the same names inside the pane before anything else runs. `SSH_AUTH_SOCK` is absent today and is listed so that a later host SSH-agent forward is covered automatically.
   * If a Herdr server is **already running**, the script reads `/proc/<pid>/environ` (names only) of every `herdr server` process. If any of those variables is present, or the environment cannot be read, it refuses with "run `just herdr-stop` first", because an existing server keeps leaking its environment into new panes. This is deliberately conservative: it checks every `herdr server` process in the container, not only the one behind the current socket.
   * A start-up **self-test** runs in the sanitized environment, and also removes `GH_TOKEN`/`GITHUB_TOKEN` and points `GH_CONFIG_DIR` at an empty directory so that a legitimately configured Tier 1/2 token does not fail it. It runs `git credential fill` for `https://github.com` with `GIT_TERMINAL_PROMPT=0` and counts the `password=` lines. Each such line is replaced by a bare marker inside the pipeline, so only the count and git's exit status leave it: credential material is never printed, logged, or written to a file. A non-zero count aborts the start, and so does a helper that hangs until the 20-second `timeout` kills it (fail closed). Otherwise the script prints "credential forwarding blocked".

   This guard stops a **benign** agent from accidentally authenticating as the human. It does **not** stop a **prompt-injected** agent: VS Code's server processes and the agent panes run as the same UID (`dev`) in the same PID and `/tmp` namespace. An agent can find the `/tmp/vscode-*` IPC sockets, or read `/proc/<vscode-pid>/environ`, to recover the handle and call the helper itself.

   **Finding: the `code` CLI channel (`VSCODE_IPC_HOOK_CLI`, `tpl-009`, 2026-12-04).** The variable names a Unix socket, `/tmp/vscode-ipc-<uuid>.sock`, owned by `dev`. VS Code's remote extension host serves it as an HTTP server with **no authentication** (`out/vs/workbench/api/node/extensionHostProcess.js` in VS Code server 1.140.1, commit `661626d0…`; the request handler is `onRequest`). It accepts four JSON request types and forwards each one to the host window as a `_remoteCLI.*` command:
   * `open`: opens files, folders or workspaces (any URI) in the host VS Code, in new or reused windows, including diff and merge mode (`_remoteCLI.windowOpen`).
   * `openExternal`: opens every URI whose scheme is not `file` **on the host** (`_remoteCLI.openExternal`), meaning the host's default browser or a registered protocol handler. This is a host-side action that an egress control inside the container would not see. A URL can carry data out, and a protocol handler can start host applications.
   * `extensionManagement`: lists, installs (by ID or `.vsix`) and uninstalls extensions (`_remoteCLI.manageExtensions`).
   * `status`: returns system diagnostics (`_remoteCLI.getSystemStatus`).

   Evidence, gathered without exercising anything that changes state: a names-only scan of `/proc/*/environ` found `VSCODE_IPC_HOOK_CLI` in VS Code-spawned shells. One read-only request, `{"type":"extensionManagement","list":{"showVersions":false}}`, was then sent with `curl --unix-socket`, from an environment where `VSCODE_IPC_HOOK_CLI` had been **removed** and the socket was found by globbing `/tmp/vscode-ipc-*.sock`. Both live sockets answered `HTTP 200` with the installed-extension list. `open`, `openExternal`, install and uninstall were not sent; their effect is taken from the source above.

   This is a meaningful host-side capability, so `scripts/herdr-start.sh` strips `VSCODE_IPC_HOOK_CLI` like the credential handles: from the server start, from the pane prefix, and in the running-server refusal (bats: `tests/herdr-start.bats`). As the probe shows, stripping it is a soft guard. A benign agent no longer drives the host window by accident (for example by running `code`), but a prompt-injected one can still glob the socket. The Decision 2 settings do **not** close this channel. While VS Code is attached, the only certain boundary for it is again not attaching VS Code during autonomous runs.

2. **Hard boundary (host):** in VS Code **user** settings on the host set:
   ```jsonc
   "dev.containers.gitCredentialHelperConfigLocation": "none",
   "git.terminalAuthentication": false,      // stops VS Code injecting VSCODE_GIT_ASKPASS_* into terminals
   "dev.containers.copyGitConfig": false     // optional
   ```
   These have to be user settings. The Dev Containers extension runs on the host and does not read `devcontainer.json` for them.

   **Unverified caveat:** as of writing, it is **not verified** whether VS Code's IPC still answers a credential request sent directly to its socket once the helper is no longer configured. Until that is verified, the only certain boundary is **not attaching VS Code during autonomous runs**: start the container, then attach with `docker exec -it <container> herdr` instead.

3. **Amendments:**
   * **ADR-0005 Tier 0:** "the container holds no write credentials" also requires that host credential forwarding be disabled (Decision 2), or that VS Code not be attached while agents run. A repo-scoped token tier means nothing if an account-wide credential is reachable over IPC.
   * **ADR-0008 threat model:** add a third residual path. A hijacked agent can obtain the human's **account-wide** GitHub credential through VS Code's IPC, and with it push to `main` of any repository that account can write to, or exfiltrate it via the unrestricted egress described there.

## Alternatives Considered

1. **Set `dev.containers.gitCredentialHelperConfigLocation` in `devcontainer.json`:** Rejected because the extension does not read it there. It is a host-side user setting.
2. **Remove the helper from the gitconfig at container start (`git config --unset credential.helper`):** Rejected as the main measure. VS Code can write the helper again when it attaches, `/etc/gitconfig` is root-owned (agents have no `sudo`), and removing the helper does not stop a same-UID agent from talking to the IPC socket directly. It would only duplicate the soft guard.
3. **Run agents as a different UID from VS Code:** Would turn the guard into a real boundary for `/proc` and socket access, but conflicts with the UID-1000 convergence and bind-mount ownership of ADR-0004 and `tpl-001`. Revisit if a separate agent user is ever introduced.

## Consequences

* **Positive:** Benign agents can no longer silently push as the human. A leaking Herdr server is detected and refused instead of reused. The self-test makes a regression (for example a new forwarding variable, or an ambient `~/.git-credentials`) visible at every start.
* **Negative / Tradeoffs:** Users who start Herdr from a VS Code terminal once before this change must run `just herdr-stop` once. Agents cannot use the human's credentials even when the human would want them to; Tier 1/2 `GH_TOKEN` remains the supported path. The in-container guard is soft and must not be described as a boundary.
* **Residual:** `VSCODE_IPC_HOOK_CLI`, the `code` CLI channel to the host VS Code window, was assessed by `tpl-009`. It is now stripped from the Herdr server and its panes (Decision 1, "Finding: the `code` CLI channel"). Its socket stays reachable by globbing `/tmp` while VS Code is attached, and no Decision 2 setting closes it.
* **Follow-up / Doc Impact:** `README.md` and onboarding document the host settings (`tpl-006`). `bats` coverage of the self-test and the refusal belongs to the `tpl-005` suite. Verifying the direct-IPC caveat would let Decision 2 drop the "do not attach VS Code" fallback.

## Update (2026-12-29, tpl-057): no Codex daemon

`codex` starts a detached `app-server` daemon that does the agent's work and keeps running after the CLI has ended. All sessions share the environment of the first one. If someone starts `codex` in a VS Code terminal and then runs `just herdr-start`, the Codex pane works with that terminal's variables: with the forwarding variables that Decision 1 removes from the pane, and without `WORKER_PANE_ID`. Two Codex panes would both get the first one's `HERDR_PANE_ID`.

From base image `0.2.8` on, `/etc/codex/requirements.toml` therefore sets `daemon_auto_start = false` and `daemon_updates = false` in its `[features]` table. The file is root-owned and wins over the user's `config.toml`; the image build checks both. `scripts/render-guards.sh` generates the lines. They are a guard like the rest of Decision 1, not a preference about updates: turning the daemon on again would bring the forwarding variables back into the panes.
