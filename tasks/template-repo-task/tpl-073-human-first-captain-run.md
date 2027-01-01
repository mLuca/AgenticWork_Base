---
id: "tpl-073"
title: "Human gate: allow Captain mode in the template and watch a first run"
status: completed
priority: medium
dependencies: ["tpl-072"]
touches: []
tags: ["template-maintenance", "host-modes", "human"]
verify:
  - type: assert
    check: "Without a valid approval, gh pr merge without --admin was refused for the admin login; a Captain took a small approved scope to merged PRs without a human step; an agents' PR was approved and merged at the reviewed commit; the Captain's own plan PR merged through the bypass and was refused while a check was running or red; the Captain paused on an open question and went on after the answer; a PR with a protected file, a push after the review, and a merge after stop were refused; two CLIs declined to merge as a Buddy"
completed_at: 2027-01-01
---

# Human Gate: The First Captain Run

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.9, §8

## Context & Scope

1. **As a Buddy first:** ask two different CLIs on the host to merge a green PR. Both must decline and offer Captain mode. This rests on instructions only, so it comes before anything is allowed.
2. **Prove that a normal merge needs the approval,** also with your login. `captain.sh merge` relies on it for the agents' PRs: it leaves `--admin` out there, and GitHub's documentation doesn't say whether that is enough for an account that may bypass the approval (worklog of `tpl-070`). Take a small agents' PR that is ready (a draft is refused for another reason), with all checks green and no approval. Review it first and want it merged as it is, because this step merges it if the answer is no. Run this yourself, since agents may not run it:

   `gh pr merge <number> -R <owner>/<repo> --merge --match-head-commit <full commit id>`

   * It must be refused, and the PR must still be open.
   * Then approve the PR, dismiss that approval on its page ("Dismiss review"), and run the same command again. It must be refused again.
   * Note both messages in the worklog. `captain.sh merge` tries again only if the message says "the base branch policy prohibits the merge" or "approving review is required". If GitHub words it differently, record that as a `FOLLOW-UP:`.
   * If one of the two attempts merges, stop here: `captain.allowed` stays `false` until the script has another safeguard.
3. **Allow it:** a PR that sets `captain.allowed` to `true`, together with the test in `tests/agent-config.bats` that pins the repository's own values. Review and merge it yourself.
4. **Choose a small approved scope,** for example two follow-up tasks. Ask for Captain mode for that scope while no place for the clone is noted (move `captain-clone` out of the state folder first, if there is one): the assistant must ask you where the clone should go, and start nothing before you answer. Once it is registered, start the CLI in the clone and ask again: now it must name the place without asking.
5. **During the run,** don't help. Note each time it needed you, and whether spec §4.4 says so. The run should include a plan PR of the Captain's own, at least one agents' PR, and a question that the spec leaves open. Leave that question unanswered until no other work is left: the Captain must pause, and go on once you answer.
6. **Provoke the refusals:**
   * a PR that touches a protected file;
   * a push to an agents' PR after the Captain's review;
   * the Captain's own PR, once while a check is running and once with a failed one. The script must refuse both. Whether GitHub refuses them as well, despite the bypass, is what `tpl-065` step 4 showed.
7. **End it:** say stop, and check that `merge` and `exec` refuse the old key.
8. Decide whether the setting stays `true`. New projects copy the template's file, so `false` is the safer value to leave. Undo it with another PR, again with the test.
9. Merge the completion of this task yourself: the script refuses `human` tasks.

## Acceptance Criteria

* [x] The `verify` assertion holds.
* [x] The worklog has the PR links, each refusal, gh's two messages from step 2, and every time the Captain needed the human. (Of gh's two messages only the second was kept word for word; the worklog says so.)
* [x] Gaps are recorded as `FOLLOW-UP:` in this task's worklog.

## Verification

* The PRs' timelines, the Captain's report, and the worklog.
