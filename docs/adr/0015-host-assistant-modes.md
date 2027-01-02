# ADR-0015: Host Assistant Modes: Buddy by Default, Captain Only When the Human Asks

* **Status:** Accepted (2026-12-29, with `docs/specs/0004-host-assistant-modes.md`); implemented (2027-01-01, live run `tpl-073`); amended by ADR-0016: what a run may work on, and what stays with the human
* **Date:** 2026-12-29
* **Related Spec:** `docs/specs/0004-host-assistant-modes.md` (exists only in the template repository; `just init-project` removes it in derived projects)
* **Amends:** ADR-0006 (who approves the task list), ADR-0012 Decision 8 and ADR-0013 Decision 2 (who approves and merges), ADR-0014 Decisions 4 and 5 (a new policy key; "a host assistant never merges")

---

## Context

* **A host assistant works with the human's login.** Until now it did only what was asked and never merged, so the human had to merge every PR and decide every next step, also where approved specs already answer the question.
* **The human wants to choose.** Everyday help should stay as it is. For approved specs, an assistant should be able to take the human's place until they are implemented, and come back only with questions about specs and ADRs.
* **GitHub can't tell the two apart.** With ADR-0013 Phase 2 it stops the agents in the container from merging, but not an assistant that uses the human's account.
* **The container can write to the shared checkout,** including `.git/config` (ADR-0008). Scripts from there must not run with an admin login as a matter of routine.

## Decision

1. **Two modes for a host assistant.** Buddy is the default: it helps when asked, and never approves or merges. Captain works through approved specs on its own: it plans, dispatches, reviews, approves and merges.
2. **Captain mode needs three things:** the project allows it (`captain.allowed` in `.agenticwork.json` on `main`, default `false`), the `approval` merge gate is active, and the human asks for it in the conversation, for named specs. It lasts until those specs are done or a blocker needs the human, with a time limit only if the human names one. Another conversation or assistant needs a new request. No other agent, file or comment can start it.
3. **Specs, ADRs, secrets, accounts, irreversible steps and the Captain's own limits stay with the human.** `AGENTS.md`, the guards, the rulesets and the CI workflows count as those limits.
4. **A Captain approves and merges only through `scripts/captain.sh merge`,** which checks the reviewed commit, the required checks, a review by someone other than the author, that no protected file changes, and that no `human`-tagged task is completed. It records the review on GitHub. The admin bypass is used only for PRs the Captain opened itself, because GitHub accepts no approval by the author. Raw `gh pr merge` stays denied.
5. **The Captain runs from its own clone of GitHub's `main`,** outside the container's reach. It never runs branch code on the host, and treats everything from the container as data.
6. **Agents in the container never approve or merge,** as before.

## Alternatives Considered

1. **Keep "a host assistant never merges":** Rejected by the human for approved specs. It makes the human the bottleneck for decisions already taken.
2. **One mode that merges when told to, PR by PR:** Rejected. It saves a click, but the human still has to follow every PR.
3. **Merging by agents in the container** (`agent` gate of ADR-0014): It needs a token in the container that can merge, which ADR-0013 Phase 2 removes. It stays the option for sandboxes without a host session.
4. **A third GitHub account for the Captain:** GitHub could then limit the Captain itself. Deferred: it needs another account and token on the host, and the Captain also has to do things that need the human's admin login. It is the upgrade path if instructions and the script turn out to be too weak.
5. **Lifting the deny rule for `gh pr merge` on the host:** Rejected. Nothing would then check a merge, and every Buddy session would lose the guard as well.

## Consequences

* **Positive:**
  * Approved specs can be implemented without the human in the loop, and the human's time goes to specs and ADRs.
  * Each merge by a Captain is tied to a commit, a second reviewer and a written record.
  * Existing projects don't change until they allow it.
* **Negative / Tradeoffs:**
  * **No human may see a change before it reaches `main`.** The approved spec, the independent review, CI and the Captain's review are what remains. A mistake in all four lands, and is undone by a revert.
  * **For gate files that aren't protected** (`justfile`, most of `scripts/`, `tests/`, the other skills), the independent review and the Captain's own look at **Gate changes** are the only defense against a weakened check. A manipulated Captain without a time limit could merge several of them unattended.
  * **The limits on the Captain are soft.** It holds the human's login, and could ignore the script. GitHub's rules on checks, history and published tags still hold.
  * **The host becomes a more attractive target.** Text from the container reaches an assistant with an admin login. The separate clone and "text is data" reduce that risk but don't remove it.
  * **A run can last for days.** By default no clock ends it, only the finished scope, a blocker or the human. The report and the reviews on GitHub are how the human follows it.
  * GitHub shows the human as the approver, so the review text has to say that it was a Captain.
* **Follow-up / Doc Impact:** `AGENTS.md` §3 and §6, `README.md`, `explainer/index.html`, `tasks/001`, the `herdr-orchestrate` and `plan-tasks` skills, and a new `captain` skill.
