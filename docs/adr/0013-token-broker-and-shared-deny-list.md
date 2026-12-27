# ADR-0013: Token Broker Sidecar and One Deny List for Every Agent CLI

* **Status:** Proposed (accepted when the human approves `docs/specs/0002-agent-agnostic-guards.md`)
* **Date:** 2026-12-27
* **Related Spec:** `docs/specs/0002-agent-agnostic-guards.md`
* **Amends:** ADR-0012 Decision 2 (token delivery) and ADR-0008 (devcontainer layout; prepares the egress proxy)

---

## Context

* Every agent, every CLI and every process they start run as the same user `dev` in one container. The agents' GitHub token lives in `.env` in the bind-mounted workspace, so any process can read it, whatever a CLI's deny list says.
* Deny lists are per CLI and uneven: Claude Code and `agy` have them, Codex (installed) has none, and Copilot CLI (a likely future addition) isn't configured. They match literal command prefixes, so another spelling of the same command passes.
* With the token, an agent can merge a PR whose checks pass (spec 0001 §4.7). With open egress (ADR-0008), it can send the token anywhere.
* The human asked for guards that are agent-agnostic wherever possible, and that cover Claude Code, Codex, Antigravity and Copilot CLI wherever they can't be.
* Running a second user inside the dev container needs root at start-up, which conflicts with the rootless design (ADR-0003, ADR-0008).

## Decision

1. **The token lives only in a broker sidecar.**
   * The devcontainer moves to Docker Compose with a `dev` service (unchanged) and a hardened `broker` service: read-only root, no capabilities, `no-new-privileges`, non-root, no Docker socket. It is built from the same `build:` section, so there is one image pin.
   * Every project-specific value stays in `devcontainer.json` (`mounts`, `workspaceFolder`), because Dev Containers doesn't expand its variables in Compose files.
   * The token and the trusted `owner/repo` live in a named volume mounted only into `broker`. The human fills that volume from the host with `docker exec … broker-setup`, with no host path, which works on Windows too. An empty volume is Tier 0. `.env` no longer holds `GH_TOKEN`.
2. **The broker performs an allow list of operations and nothing else, against its configured repository only.**
   * **Pushes:** it accepts `task/*`, `plan/*` and `fix/*` branches into its own bare mirror (fast-forward only, no tags at all) and forwards them to GitHub.
   * **Deletions:** only for those prefixes, and only with the expected SHA (`--force-with-lease`).
   * **API:** typed, validated operations for the PR, CI-log and read-only rules calls the recipes use today. Merge, approve, repository settings and every other endpoint are refused and logged.
3. **The broker never reads the workspace.** Its code is baked into the base image, and it keeps its own mirror, so neither edited scripts nor a tampered `.git/config` run next to the token.
4. **Recipes keep their interface, envelopes and exit codes.**
   * `scripts/agent-github.sh` replaces the free-form `agh_gh` with typed functions, and its callers change mechanically.
   * The library also keeps the remote-tracking refs in step after each push and delete.
   * A missing broker or token means exit 3, as in Tier 0.
5. **One canonical deny list, rendered for four CLIs.**
   * A tracked source file lists the denied actions once.
   * **Rule files:**

     | Who | File | Owner |
     | :--- | :--- | :--- |
     | Claude Code | managed settings | root, in the image |
     | Codex | `/etc/codex/requirements.toml` | root, in the image |
     | Copilot CLI | managed settings | root, in the image |
     | `agy` | its user settings, seeded at container start with the workspace path filled in | the agent (can edit it) |

     Copilot is rendered only once its schema is verified against a pinned version.
   * **Command families:** inside the container the list denies whole command families (`gh`, `git push`, each in its bare and argument form) rather than specific spellings, because every CLI matches by prefix and reordered flags slip through.
   * **Drift test:** it fails when a CLI misses a rule its format can express. The source names the rules a format can't express, such as Codex read denies while its sandbox is off.
6. **Rollout in two phases:** the shared deny list first, then the broker.

## Alternatives Considered

1. **Deny lists for all four CLIs only:** Rejected as the main protection. They stay soft, and the token stays readable. Kept as the second layer (Decision 5).
2. **A second user inside the dev container:** Rejected. It needs a root entrypoint or `sudo`, which breaks the rootless design, and VS Code's `overrideCommand` makes the entrypoint fragile.
3. **Token in a host file or directory mounted into the broker:** Rejected. A missing single file fails start-up or becomes an empty directory, and a host path in the Compose file isn't portable to Windows hosts.
4. **Broker reads the workspace `.git` read-only:** Rejected. A tampered `.git/config` (`core.fsmonitor`, `credential.helper`) would run commands in the process that holds the token.
5. **`git`/`gh` wrapper scripts earlier on `PATH`:** Agent-agnostic but soft (`/usr/bin/gh` bypasses them), and unnecessary once the dev container has no token.
6. **Agent identity (GitHub App or machine user) with one required approval:** Complements this decision rather than replacing it: it limits what a leaked token can do. It stays the upgrade path from spec 0001 §4.7.

## Consequences

* **Positive:**
  * The token and the merge gate no longer depend on which CLI runs the agent or how it spells a command.
  * The broker's log records every GitHub operation agents performed.
  * The broker refuses every tag, which closes spec 0001's tag-squatting risk for agents.
  * The Compose layout is the one ADR-0008's egress proxy needs.
  * New CLIs inherit the deny list through a renderer instead of being forgotten.
* **Negative / Tradeoffs:**
  * A second service to start and keep healthy, broker code to maintain inside the base image, and a one-time `broker-setup` per project to move the token out of `.env`, and a mechanical change to the library's callers.
  * The broker doesn't close the VS Code credential channel (ADR-0010) or egress (ADR-0008).
  * A leaked token can still merge until agent identity (Alternative 6) is adopted.
