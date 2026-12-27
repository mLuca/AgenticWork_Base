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

1. **The token lives only in a broker sidecar.** The devcontainer moves to Docker Compose with a `dev` service (unchanged) and a `broker` service. The token is a host file outside the workspace, mounted read-only into `broker` only. `.env` no longer holds `GH_TOKEN`.
2. **The broker performs an allow list of operations and nothing else.** It accepts pushes of `task/*`, `plan/*` and `fix/*` branches (fast-forward only, no tags) into its own bare mirror and forwards them to GitHub. It also exposes the PR, CI-log and read-only rules operations the recipes use today. Merge, approve, repository settings and every other endpoint are refused and logged.
3. **The broker never reads the workspace.** Its code is baked into the base image, and it keeps its own mirror, so neither edited scripts nor a tampered `.git/config` run next to the token.
4. **Only `scripts/agent-github.sh` changes on the agent side.** Recipes keep their interface, envelopes and exit codes. A missing broker or token means exit 3, as in Tier 0.
5. **One canonical deny list, rendered for four CLIs.** A tracked source file lists the denied actions once. Renderers write Claude Code's and Copilot CLI's managed settings (root-owned, in the image), `agy`'s settings and Codex's execpolicy rules (seeded user files), including for CLIs that aren't installed yet. Inside the container the list denies whole command families (`gh`, `git push`) rather than specific spellings, because every CLI matches by prefix and reordered flags slip through. A drift test fails when a CLI misses a rule its format can express, and the source names the rules a format can't express, such as Codex read denies while its sandbox is off.
6. **Rollout in two phases:** the shared deny list first, then the broker.

## Alternatives Considered

1. **Deny lists for all four CLIs only:** Rejected as the main protection. They stay soft, and the token stays readable. Kept as the second layer (Decision 5).
2. **A second user inside the dev container:** Rejected. It needs a root entrypoint or `sudo`, which breaks the rootless design, and VS Code's `overrideCommand` makes the entrypoint fragile.
3. **Broker reads the workspace `.git` read-only:** Rejected. A tampered `.git/config` (`core.fsmonitor`, `credential.helper`) would run commands in the process that holds the token.
4. **`git`/`gh` wrapper scripts earlier on `PATH`:** Agent-agnostic but soft (`/usr/bin/gh` bypasses them), and unnecessary once the dev container has no token.
5. **Agent identity (GitHub App or machine user) with one required approval:** Complements this decision rather than replacing it: it limits what a leaked token can do. It stays the upgrade path from spec 0001 §4.7.

## Consequences

* **Positive:**
  * The token and the merge gate no longer depend on which CLI runs the agent or how it spells a command.
  * The broker's log records every GitHub operation agents performed.
  * The Compose layout is the one ADR-0008's egress proxy needs.
  * New CLIs inherit the deny list through a renderer instead of being forgotten.
* **Negative / Tradeoffs:**
  * A second service to start and keep healthy, broker code to maintain inside the base image, and a one-time host step per project to move the token out of `.env`.
  * The broker doesn't close the VS Code credential channel (ADR-0010) or egress (ADR-0008).
  * A leaked token can still merge until agent identity (Alternative 5) is adopted.
