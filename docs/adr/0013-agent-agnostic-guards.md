# ADR-0013: Agent-Agnostic Guards: One Deny List, a Separate Agent Identity, and a Token Broker When Triggered

* **Status:** Accepted (2026-12-27, with `docs/specs/0002-agent-agnostic-guards.md`); Phase 1 implemented (2026-12-28, `tpl-032` to `tpl-034`); Phase 2 implemented (2026-12-30, `tpl-059` to `tpl-065`); Phase 3 not implemented yet, it waits for a trigger
* **Date:** 2026-12-27
* **Related Spec:** `docs/specs/0002-agent-agnostic-guards.md` (exists only in the template repository; `just init-project` removes it in derived projects)
* **Amends:** ADR-0005 and ADR-0012 Decision 2 (whose token Tier 2 uses), ADR-0012 Decision 8 and spec 0001 Decision D1 (the merge gate becomes hard)
* **Amended by:** ADR-0014 (Decision 2 applies to projects that declare the `approval` merge gate), ADR-0015 (a Captain on the host may give the approval)
* **Correction (2026-12-29, while planning Phase 2):** in Decision 2, the `creation` rule for tags is its own ruleset, `Tag creation`, which alone has the admin bypass. `Base image tags` and `Release tags` keep no bypass, because a bypass covers a whole ruleset and would let an admin login move or delete a published tag.

---

## Context

* **Same user, readable token.** Every agent, every CLI and every process they start run as the same user `dev` in one container. The agents' GitHub token lives in `.env` in the bind-mounted workspace, so any process can read it, whatever a CLI's deny list says.
* **The token can merge.** The token acts as the human's account. The ruleset requires 0 approvals, so with that token an agent can merge a PR whose checks pass (spec 0001 §4.7). With open egress (ADR-0008), it can send the token anywhere.
* **Deny lists are uneven.** They're per CLI: Claude Code and `agy` have them, Codex (installed) has none, and Copilot CLI isn't configured. Rules sit in files agents can edit. All four CLIs match by literal prefix, so another spelling of the same command passes.
* **What the human asked for.** Guards that are agent-agnostic wherever possible, and cover Claude Code, Codex, Antigravity and Copilot CLI wherever they can't be. Each guard has to be worth its upkeep, and adding a CLI has to stay mechanical.
* **Two ways to take the merge out of the agents' hands, at very different cost.**
  * A token broker sidecar keeps the token out of the container, but needs a Docker Compose migration and custom git and API proxy code.
  * A separate agent identity with a required approval makes GitHub enforce the human's approval, with settings only.

## Decision

1. **Phase 1: one canonical deny list, rendered per CLI.**
   * A tracked, CLI-agnostic source file lists the denied actions once.
   * **Rule files:**

     | CLI | File | Can agents edit it? |
     | :--- | :--- | :--- |
     | Claude Code | `/etc/claude-code/managed-settings.json` | No (root-owned, in the image) |
     | Codex | `/etc/codex/requirements.toml` | No (root-owned, in the image) |
     | `agy` | its user settings, seeded at container start with the workspace path filled in | Yes |

   * Copilot CLI's mechanism is recorded now, and its renderer is added with the CLI.
   * **Command families:** inside the container the list denies whole command families (`gh`, `git push`, bare and with arguments) rather than spellings.
   * **Drift test:** it fails when a CLI misses a rule its format can express. The source names the rules a format can't express.
2. **Phase 2: the agents get their own GitHub identity, and `main` requires the human's approval,** in every project that declares `merge_gate: "approval"` in `.agenticwork.json` (ADR-0014). `human` stays the default.
   * **Identity and token:** a machine user, invited only to agent-run projects, with a classic token without `workflow`, `admin:*` or `delete_repo`. It replaces the human-account token as Tier 2.
   * **Approval ruleset:** `setup-github` adds one requiring 1 approval, with stale approvals dismissed on push and the last push approved. Its only bypass is the admin role for pull requests, so the human's own PRs still merge.
   * **Tags (template only):** the `Base image tags` and `Release tags` rulesets gain a `creation` rule with an admin bypass in `always` mode, because tag rulesets have no pull-request mode.
   * **Checks:** `publish` verifies that at least one `pull_request` rule on `main` requires an approval with both push settings. `setup-github` verifies every ruleset's exact bypass list, the tag rule included.
   * **Token expiry:** 90 days at most, stated explicitly because classic tokens allow no expiry.
3. **Phase 3: a token broker sidecar, designed now and built when triggered.**
   * **Design** (spec 0002 §4.5): Docker Compose; a hardened broker built from the same image pin; the token and `owner/repo` in a named volume that only the broker mounts; its own bare mirror; a receive hook for agent branches only; a typed, allow-listed API.
   * **Triggers:** ADR-0008's egress proxy is needed, another secret has to enter the container, agents start working with untrusted input, or the human decides a readable token is no longer acceptable.
4. **Adding a CLI is a six-item checklist** (spec 0002 §4.6). Every hard guard is agent-agnostic and needs no change.

## Alternatives Considered

1. **Deny lists only:** Rejected as the main protection. They stay soft, and the token stays readable and able to merge. Kept as Phase 1's soft layer.
2. **Broker first, before or instead of an agent identity:** Deferred, not rejected. It protects more (the token itself, every non-allow-listed call), but at far higher build and upkeep cost. A required approval already makes the merge, the gate that matters most, hard.
3. **A second user inside the dev container:** Rejected. It needs a root entrypoint or `sudo`, which breaks the rootless design (ADR-0003), and VS Code's `overrideCommand` makes the entrypoint fragile.
4. **GitHub App instead of a machine user:** Deferred to Phase 3. Its short-lived tokens need the App's private key to mint them, and inside the container that key is worse than a token. The broker can hold it.
5. **Rendering Copilot's rules before it's installed:** Rejected. It would freeze a format no installed CLI can confirm.
6. **`git`/`gh` wrapper scripts earlier on `PATH`:** Agent-agnostic but soft, since `/usr/bin/gh` bypasses them.

## Consequences

* **Positive:**
  * After Phase 2, in projects with the `approval` gate, merging into `main` needs the human's approval, whatever CLI runs the agent and even if the token leaks.
  * Agents can't create tags, which closes spec 0001's tag-squatting risk.
  * Codex gets deny rules, and Claude Code's and Codex's rules move out of the agents' reach.
  * A new CLI inherits every hard guard and gets its soft rules from a renderer.
  * The broker's design is ready for the day a trigger occurs.
* **Negative / Tradeoffs:**
  * **New one-time steps** for projects that choose `approval`. A second GitHub account, a classic token that reaches every repository the machine user is invited to, and per-project setup steps.
  * **The human's routine changes.** The human approves before merging, and the human's own PRs merge through an admin bypass on the approval ruleset.
  * **Until Phase 3, the token stays readable** inside the container. A leaked token can still push agent branches and open or comment on PRs, but can't merge, approve or create tags.
