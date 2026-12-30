# ADR-0014: Project Configuration: Workflow Defaults in the Repository, Security Only as a Ceiling

* **Status:** Accepted (2026-12-27, with `docs/specs/0003-project-configuration.md`); step 1 implemented (2026-12-28, `tpl-035` to `tpl-039`); step 2 implemented (2026-12-30, `tpl-059` to `tpl-065`); step 3 not implemented yet
* **Date:** 2026-12-27
* **Related Spec:** `docs/specs/0003-project-configuration.md` (exists only in the template repository; `just init-project` removes it in derived projects)
* **Amends:** ADR-0005 (the tier is declared and capped; Tier 1 becomes a supported read-only mode), ADR-0012 Decision 8 (one exception to "agents never merge"), ADR-0013 Decision 2 (the required approval is chosen per project)
* **Amended by:** ADR-0015 (policy key `captain.allowed`; Decision 5's "a host assistant never merges" gets one exception)

---

## Context

* **One workflow for every project.** The Worker and Reviewer CLIs, the limit of open agent PRs, the CI wait, the ready-on-green step and the paths listed under **Gate changes** are hardcoded in scripts. The token tier is implicit in whether `.env` holds a token.
* **One security profile for every project.** ADR-0013 Phase 2 would require a second GitHub account and the human's approval everywhere. That suits a public project, but is overhead for a personal prototype, and a throwaway sandbox may even want agents to merge.
* **Agents edit tracked files.** A setting in the repository can be changed on any branch, so it can't be the thing that keeps an agent out of `main`.

## Decision

1. **One tracked file, `.agenticwork.json`** (plain JSON, read with `jq`), with built-in defaults for every key. Without the file, everything behaves as before. A single reader validates it and rejects unknown keys, wrong types and out-of-range values.
2. **Recipes read it from `main` as last synced,** never from the working tree, so a branch can't change its own rules by accident. The file is always a gate path, so every change to it is listed in the PR body. Two deliberate exceptions: the gate validates the working tree's file, so an invalid value fails the PR's own CI, and `setup-github`, run by the human on the host, reads its own checkout without `jq`.
3. **Two kinds of keys:**
   * **Ergonomic defaults** (Worker and Reviewer CLI, PR limit, ready on green, CI wait, `verify` timeout, extra gate paths). Arguments and environment variables still override them. Gate paths can only be added.
   * **Policy keys** can only make the recipes stricter than GitHub and the token allow:
     * `github.tier` is a ceiling: 0 never loads a token, 1 allows reads only, 2 behaves as ADR-0012.
     * `github.merge_gate` declares who merges: `approval` (ADR-0013 Phase 2, GitHub requires the human's approval), `human` (the default and today's behavior), or `agent` (sandboxes only).
4. **GitHub stays the boundary.** Only `setup-github`, run by the human with their own login, changes rulesets; removing the approval ruleset needs the human's confirmation. `publish` verifies what the declared gate needs on GitHub and exits 3 when it's missing.
5. **The `agent` gate merges only through `just merge`,** only `task/*` PRs whose task is `completed` and `approved`, that are ready and conflict-free, with every required check green on the pushed head and no gate changes in that head's diff. It needs tier 2 and `ready_on_green`, and it doesn't combine with ADR-0013's broker, which refuses merges. Everything else stays the human's. Agents still never run `gh` themselves, and a host assistant never merges.

## Alternatives Considered

1. **Separate switches for "four eyes" and "agent may merge":** Rejected. They contradict each other (GitHub's required approval stops an agent merge anyway), and one enum names the three coherent profiles.
2. **Required approval for every project (ADR-0013 Phase 2 as written):** Rejected as the default. It needs a second GitHub account before a project's first publish. Recommended for public or shared projects instead.
3. **Reading the working tree's copy:** Rejected. A branch could change the limits it's checked against.
4. **JSONC or YAML:** Rejected. The shell scripts would need a second parser.
5. **No agent merge at all:** Rejected as a lock-in. With its conditions, and refused for gate changes, it's a reasonable choice for a sandbox.

## Consequences

* **Positive:**
  * A project chooses its profile in one reviewed file, and setting up for it (`setup-github`, `.env.example`) follows from that file.
  * Today's behavior is the default, so existing projects don't change.
  * Projects can flag their own manifests and linter configs as gate changes.
  * A read-only Tier 1 exists for projects that want agents to watch CI but not publish.
* **Negative / Tradeoffs:**
  * **The declared profile is only as true as GitHub's state.** Local refs are agent-writable, so a hostile agent can make the recipes read another policy. Only `approval` is enforced by GitHub; `human` and `agent` rely on the recipes and the agents' restraint.
  * **The `agent` gate removes the human's review before `main`** for task PRs without gate changes. A project whose gate paths miss a check-relevant file lets agents merge a weakened check.
  * One more file to read when a recipe behaves unexpectedly.
