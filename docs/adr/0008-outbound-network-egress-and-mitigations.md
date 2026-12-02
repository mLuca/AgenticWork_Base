# ADR-0008: Residual Container Risks (Network Egress and Bind-Mounted `.git`), Incident Runbook, and Proxy Upgrade Path

* **Status:** Accepted (partially superseded by ADR-0010: adds VS Code credential forwarding as a path to account-wide credentials)
* **Date:** 2026-12-02

---

## Context

The DevContainer isolates the rest of the host filesystem, the Docker daemon, and other projects' source trees and auth volumes, while agents run unprompted (`--dangerously-skip-permissions`, `approval_policy = "never"`, `toolPermission: "always-proceed"`). Two residual attack paths remain when an agent is hijacked by a prompt injection (from a dependency README, issue text, test fixture, or fetched webpage):

1. **Unrestricted outbound network egress:** An injected agent can send this project's source code, the per-project OAuth tokens in `~/.claude` / `~/.codex` / `~/.gemini`, or a Tier 1/2 `GH_TOKEN` to any remote host.
2. **Host code execution via the bind-mounted `.git/` directory:** Because the project repository—including `.git/`—is bind-mounted and writable from inside the container, a hijacked agent can modify `.git/config` (e.g., setting `core.fsmonitor`, `core.sshCommand`, `diff.external`, `credential.helper`, or a Git alias) or write a script into `.git/hooks/`. The next `git status`, `git log`, or `git push` run **on the host** will then execute attacker-controlled code outside the container.

Adding `iptables`/`ipset` egress filtering inside the devcontainer today carries high operational fragility:
* IP-based allowlists break whenever CDNs (GitHub, model APIs, package registries) rotate IPs.
* Even domain allowlists leak via DNS tunneling if the container can resolve arbitrary domains directly.
* `iptables` requires `NET_ADMIN` and a root container entrypoint (`containerUser: root`), complicating our rootless container design.

## Decision

1. **State both residual risks plainly in `README.md` Pillar #1 ("Isolation"):**
   * The container isolates the host filesystem outside the project and isolates other projects' code and credentials.
   * It does **not** block outbound network exfiltration of the active project or its per-project tokens, and it does **not** prevent a hijacked agent from tampering with the bind-mounted `.git/config` or `.git/hooks/` (which executes on the host if you run unguarded `git` commands there).
2. **Apply low-friction mitigations requiring zero network plumbing:**
   * Keep `GH_TOKEN` at **Tier 0** (no token) or **Tier 1** (read-only) per ADR-0005.
   * Never place unrelated secrets, cloud credentials, or host SSH keys in the container.
   * Keep per-project CLI auth volumes isolated so any token compromise is bounded to one project.
   * Before running host `git` commands after any suspicious session, inspect `.git/config` and `.git/hooks/` with a plain viewer—never trigger host `git` blindly.
   * Soft CLI web-fetch deny rules (e.g., Claude Code `WebFetch`) may be added as defense-in-depth, but are **nearly symbolic**: deny lists cannot express "deny all except an allowlist", and `curl` from Bash bypasses them entirely.
3. **Incident runbook (safe bounded recovery without triggering host `.git` hooks):**
   If prompt injection, token exposure, or `.git/` tampering is suspected in a project container:
   1. Stop the container immediately (`docker stop <container>`).
   2. Revoke active OAuth sessions / rotate API keys for `claude`, `codex`, and `agy`, and revoke the project's `GH_TOKEN` (if any).
   3. Delete that project's named auth volumes (`docker volume rm agenticwork-{agy,claude,codex}-state-<devcontainerId>`).
   4. **Before running any `git` command on the host**, inspect `.git/config` and list `.git/hooks/` using a plain text viewer (`type .git\config` / `cat .git/config`, `dir .git\hooks` / `ls -la .git/hooks`) to check for injected `core.fsmonitor`, `core.sshCommand`, `diff.external`, aliases, or hook scripts. Only run host `git` once `.git/config` and `.git/hooks/` are verified clean, or run with execution hooks disabled:
      * Windows: `git -c core.fsmonitor=false -c core.hooksPath=NUL -c core.sshCommand=false -c diff.external= status`
      * Linux/macOS: `git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.sshCommand=false -c diff.external= status`
4. **Revisit triggers (when egress enforcement becomes mandatory):**
   Implement network egress control before using this workflow on:
   * Private repositories with high IP / commercial sensitivity
   * Autonomous runs processing **untrusted external inputs** (external PRs, untrusted issues/web pages, or unvetted third-party repositories/dependencies)
   * Multi-developer or shared team environments
5. **Target architecture when triggered — sidecar egress proxy (not `iptables`):**
   * Move `.devcontainer` to Docker Compose with the agent container attached **only** to an `internal: true` Docker network (no default route and no external DNS).
   * Run a lightweight allowlisting HTTPS proxy sidecar attached to both the internal network and the external bridge, exposed to the agent container via `HTTPS_PROXY`.
   * The proxy filters by hostname and performs DNS resolution itself — closing DNS exfiltration, surviving CDN IP rotation, keeping the agent container completely rootless (no `NET_ADMIN`), and causing any tool that ignores `HTTPS_PROXY` to fail closed.

## Alternatives Considered

1. **In-container `iptables`/`ipset` firewall now:** Rejected due to CDN IP rotation breakage, residual DNS exfiltration, and needing `NET_ADMIN` + root entrypoint.
2. **Full Docker Compose proxy sidecar now:** Deferred to keep single-developer project onboarding simple until one of the revisit triggers applies.
3. **Mount `.git` read-only into the container:** Rejected because Workers must create branches and commit inside the container; mounting `.git/hooks` read-only alone still leaves `.git/config` writable (so `core.fsmonitor` / `core.hooksPath` tampering would still work).

## Consequences

* **Positive:** Honest, transparent threat model covering both network exfiltration and bind-mounted `.git` host execution; incident runbook no longer triggers injected host hooks; keeps the devcontainer rootless and fast to adopt; defines a clean proxy upgrade path when triggered.
* **Negative / Tradeoffs:** Active-project code and per-project agent tokens remain reachable to exfiltration via prompt injection until the Compose proxy sidecar is adopted; host `git` hygiene depends on checking `.git/config` and `.git/hooks/` if compromise is suspected.
