# ADR-0016: The Human's Request Defines a Captain Run

* **Status:** Accepted (2027-01-02, decided by the human)
* **Date:** 2027-01-02
* **Related Spec:** `docs/specs/0004-host-assistant-modes.md` (exists only in the template repository; `just init-project` removes it in derived projects)
* **Amends:** ADR-0015 Decisions 1 to 3 (what a run may work on, and what stays with the human)

---

## Context

* **ADR-0015 ties Captain mode to approved specs.** The second run had none: the human named two task files, whose plans they had merged. It worked, but only because the request said that the tasks take the place of a spec. A Captain that reads the rules strictly would have had to refuse.
* **The rules didn't say what an instruction of the human is worth during a run.** In the first run the request said "decide what ...", and it was unclear whether that handed over the decision.
* **The rules contradicted each other on release tags.** `AGENTS.md` §3 left them to the human in both modes, while §6 let an assistant on the host do exactly what the human asks, without naming a limit.

## Decision

1. **The human's request defines the run.** It can name specs, tasks, or other work in the human's own words. A task on `main` is approved, because its plan was merged. Work that needs a spec by the workflow still gets one first, which the human approves.
2. **What the human tells the Captain in their conversation is a valid instruction,** within the red lines. It can add work, take work away, or hand over a decision. If it is unclear what is meant, the Captain asks.
3. **Red lines hold even if the human asks for it in the chat.** The human does these things, and the Captain prepares them:
   * approving the text of specs and ADRs;
   * every merge that `scripts/captain.sh` refuses, for example of a PR that changes a protected file such as a CI workflow, and every other way to approve or merge;
   * accounts, secrets and costs;
   * what can't be undone: pushing a release tag, deleting a repository, rewriting history, loosening a ruleset, changing the repository's visibility;
   * the guardrails in `AGENTS.md` §6.
4. **Closing a PR or deleting a branch that neither the assistant nor its agents created** needs a request for exactly that, in both modes. A request for a run doesn't include it.

Everything else in ADR-0015 stays: who can start a run, its three conditions, the separate clone and the checks before a merge.

## Alternatives Considered

1. **Keep specs as the only scope, and allow exceptions in the request:** Rejected by the human. Every small run would need the same explanation, and each assistant could read it differently.
2. **Let an explicit request lift every limit:** Rejected. The red lines also protect against a misunderstanding and against text from the container that passes for a request. Where the human has to act, they see what happens.

## Consequences

* **Positive:** Small tasks and fixes can be handed to a Captain without writing a spec for them, and a clear instruction isn't questioned.
* **Negative / Tradeoffs:**
  * A request in free words can be less precise than a spec. So the Captain states the scope as it understood it when it starts, and asks in case of doubt.
  * Without a spec there is less to review a PR against: only the task, the request and the ADRs.
* **Follow-up / Doc Impact:** `AGENTS.md` §3 and §6, the `captain`, `plan-tasks` and `herdr-orchestrate` skills, the texts of `scripts/captain.sh`, `README.md`, `explainer/index.html` and spec 0004.
