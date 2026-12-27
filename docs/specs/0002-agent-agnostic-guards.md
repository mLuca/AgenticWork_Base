# Spec 0002: Agent-Agnostic Guards (Token Broker and One Deny List for Every CLI)

* **Status:** Draft
* **Date:** 2026-12-27
* **Related ADRs:** `docs/adr/0013-token-broker-and-shared-deny-list.md` (Proposed; amends ADR-0012 Decision 2 and ADR-0008), ADR-0002, ADR-0003, ADR-0005, ADR-0010, ADR-0012

---

## 1. Problem Statement

The guards that keep agents inside their role are uneven, and most of them depend on which CLI runs the agent:

| Guard | Claude Code | Antigravity (`agy`) | Codex | Copilot CLI |
| :--- | :--- | :--- | :--- | :--- |
| Deny `.env` reads | `.claude/settings.json` | being added (`tpl-026`) | none (not expressible while Codex's sandbox is off) | not configured |
| Deny `gh pr merge`, force pushes, pushes to `main`, `gh repo delete`, `rm -rf /` | `.claude/settings.json` | `AGY_MANAGED` in `agent-container-init.sh` | none | not configured |
| Can the agent edit the rules? | Yes (repo file) | Yes (user file) | — | — |

Codex is installed in the image (pinned `0.172.0`) and runs with no deny rules at all. Copilot CLI isn't installed today, but the template's set of CLIs will change.

More importantly, deny lists can't protect the agents' GitHub token. Every agent, every CLI and every process it starts run as the same user `dev`, and `.env` sits in the bind-mounted workspace (on a Windows host it shows as `rwxrwxrwx`). Any process can read the token with a command no deny list names. With that token, an agent can merge a PR whose checks pass (spec 0001 §4.7, Decision D1), and with open network egress (ADR-0008) it can send the token anywhere. ADR-0010 documents a second hole of the same kind: VS Code's credential forwarding is reachable by every process of `dev`.

**Principle (from the human, 2026-12-27):** guards are agent-agnostic wherever possible. Where a guard can only be expressed per CLI, it covers the four big CLIs (Claude Code, Codex, Antigravity, Copilot CLI), whether or not each one is installed today.

## 2. Goals

* **No agent can read the agents' GitHub token**, regardless of CLI, command spelling or process: the token never enters the dev container.
* **No agent can merge, approve, delete the repository, push to `main`, force-push or delete tags**, enforced outside the agent's process.
* The recipes (`just publish`, `pr-status`, `reopen`, `pick`, `cleanup-merged`, `sync-main`, `start-task`, `close-superseded`) keep their interface, envelopes and exit codes (spec 0001 §4.3).
* The per-CLI deny rules come from **one canonical list**, rendered into each of the four CLIs' formats. A test fails when one CLI misses a rule.
* Tier 0 (no token) keeps working unchanged. Windows, macOS and Linux hosts with Docker Desktop keep working.

## 3. Non-Goals

* **Egress filtering.** The allowlisting proxy stays ADR-0008's upgrade path. This spec only moves the devcontainer to Docker Compose, which that proxy also needs.
* **Protecting the CLIs' own OAuth logins** in `~/.claude`, `~/.codex` and `~/.gemini`. They stay readable by agents (ADR-0008).
* **A separate agent identity** (GitHub App or machine user with a required approval, spec 0001 §4.7 option B). It stays the upgrade path. §4.2 explains how it combines with this design.
* **Container escape** and attacks from the host.
* **Secrets other than the GitHub token.** Projects that need more secrets get the same broker pattern later, not now.

## 4. Proposed Design

### 4.1 Layers

A guard is only as strong as the place it runs. This spec moves the important ones out of the agent's reach:

| Layer | Agent-agnostic | Strength | What it stops |
| :--- | :--- | :--- | :--- |
| Server-side rulesets (`setup-github`) | Yes | Hard | Pushes to `main`, history rewrites, tag updates and deletions, merges without green checks |
| **Token broker (new, §4.3)** | Yes | Hard against agents | Reading the token; any GitHub operation outside an allow list, including merge, approve and repository deletion |
| Host VS Code settings (ADR-0010) | Yes | Hard while applied | Agents borrowing the human's credentials through VS Code |
| `.githooks/pre-push` | Yes | Soft (`--no-verify`) | Accidental pushes to `main` and force pushes |
| **Shared deny list, rendered per CLI (new, §4.4)** | Per CLI | Soft (literal matching) | Accidental destructive commands, by a benign agent |
| `AGENTS.md` §6 and skill HARD-GATEs | Yes | Soft (instructions) | Drift by a benign agent |

With the broker in place, the deny list no longer protects the token or the merge gate. Those are enforced by the broker and the rulesets. The deny list remains a guard against mistakes.

### 4.2 Options for protecting the token (Decision D1)

* **A. Status quo plus deny lists for all four CLIs.** Cheap, but the token stays readable by any process. Every rule is bypassable by a command spelling it doesn't name. It doesn't meet the first goal.
* **B. A second user inside the dev container.** A broker process runs as another user and owns the token file. Starting a process as another user needs root at container start (an entrypoint running as root, or `sudo`). That breaks the rootless design of ADR-0003 and ADR-0008, and VS Code's `overrideCommand` makes the entrypoint fragile.
* **C. A broker sidecar container (recommended).** The devcontainer moves to Docker Compose with two services: `dev` (as today) and `broker`. Only `broker` gets the token. The two containers share no filesystem except what §4.3 lists. Agents talk to the broker over the Compose network, and the broker performs only allow-listed operations. ADR-0008's egress proxy is a third service in the same Compose file when it's needed.
* **D. Agent identity with a required approval** (spec 0001 option B). The agents get their own GitHub App or machine user, and the ruleset requires one approving review. A leaked token can then open PRs but not merge them. It complements C: C keeps the token out of reach, D limits what a leaked token can do. It stays an upgrade path (§3).

### 4.3 The broker (option C)

**Services and files:**
* `docker-compose.yml` under `.devcontainer/`, with `devcontainer.json` switching from `build` to `dockerComposeFile` and `service: dev`. The `dev` service keeps today's image, mounts, volumes and `remoteUser`.
* The `broker` service runs the **same base image** with a different command. Its code is baked into the image (`base-image/broker/`), never read from the bind-mounted workspace, because agents can edit the workspace. Changing the broker therefore means a base-image version bump, as with the `agy` settings today.
* The token lives on the host **outside the workspace**, in a file mounted read-only into `broker` only. A Compose `secrets:` entry is one way to do this. The default path is per project, for example `~/.config/agenticwork/<project>/gh-token`. `.env` no longer holds `GH_TOKEN`.
* The broker doesn't mount the workspace. It keeps its own bare mirror of the repository in a named volume.

**Git transport.** The broker never reads the workspace's `.git`, because agents can put commands into `.git/config` (`core.fsmonitor`, `credential.helper` and others, ADR-0008) that would then run where the token is. Instead:
* `dev` pushes to the broker with plain `git push` to a remote such as `http://broker:<port>/repo.git` (smart HTTP, no credentials on the internal network). The broker's receive hook accepts only `task/*`, `plan/*` and `fix/*` branches, fast-forward only, no tags. It then pushes the same ref from its mirror to GitHub with the token. Deletions are accepted only for those prefixes.
* Workflow files: the token has no Workflows permission (ADR-0012 Decision 2), so GitHub rejects such pushes. The broker passes that rejection back, and the recipe exits 3 with the host commands, as today.
* Fetching a private repository goes through the broker's mirror as well. A public repository is still fetched directly, without a token.

**API allow list.** The broker exposes a small HTTP API on the Compose network. Each operation maps to exactly the `gh` call the recipes make today:

| Operation | Used by |
| :--- | :--- |
| List and view PRs (`pr list`, `pr view`) | `publish`, `pr-status`, `reopen`, `pick`, `cleanup-merged`, `close-superseded` |
| Create and edit a PR (`pr create`, `pr edit`) | `publish` |
| Mark ready, mark draft (`pr ready`, `pr ready --undo`) | `pr-status`, `reopen` |
| Comment and close (`pr comment`, `pr close`) | `reopen`, `close-superseded` |
| Failed-run logs (`run view --log-failed`) | `pr-status` |
| Read branch rules, required checks, matching refs, PR review comments | `publish`, `pr-status`, `cleanup-merged` |

Everything else is refused: merge, approve, review, repository settings, rulesets, releases, tags, Actions, and any other endpoint. Every request and its result go to an append-only log in the broker's volume, which the human can read and agents can't change.

**Recipe changes.** Only `scripts/agent-github.sh` changes. `agh_load_token`, `_agh_git_with_token`, `agh_push`, `agh_fetch` and `agh_gh` talk to the broker instead of reading `.env`. The other scripts keep calling the same library functions. When no broker is reachable or it has no token, the library returns exit code 3 with the host commands, which is exactly Tier 0.

**Setup.** `just setup-github` prints where to put the token on the host instead of `.env`. `herdr-start`'s self-test additionally checks that `GH_TOKEN` is absent from the dev container's environment and files. ADR-0010's host VS Code settings become a documented precondition, and `just herdr-start` warns when VS Code's credential channel is still reachable.

### 4.4 One deny list, rendered for four CLIs

**What all four CLIs have in common** (checked against their documentation, and for Codex against the installed `0.172.0`):
* They match a command by its leading words. Reordered flags slip through: a rule for `git push --force` doesn't catch `git push origin --force`, and `gh pr --repo x merge` isn't `gh pr merge`. Indirect forms (`bash -c '…'`, `env gh …`, a script) slip through too.
* Their own documentation calls command rules a convenience, not a security boundary.

So the deny list doesn't chase spellings. Inside the container it denies **whole command families** that `AGENTS.md` §6 already forbids there: agents run `just` recipes, and the recipes call `git push` and `gh` as child processes, which no CLI rule sees.

**Source.** One tracked file, for example `.agents/guards.json`, lists the denied actions once:

| Action | Scope | Why it's still useful with the broker |
| :--- | :--- | :--- |
| `gh` (every subcommand) | Container | Agents use the recipes. Prefix matching can't tell `gh pr view` from a merge with reordered flags |
| `git push` (every form) | Container | Same reason; also covers `--force`, `--no-verify` and pushes to `main` in any order |
| `curl`/`wget` to `api.github.com` | Container | Not expressible as a prefix rule in most CLIs; listed as a known gap. The broker covers it |
| Reading `.env`, `.env.*` (except `.env.example`) | Container and host | Other secrets may live there |
| `rm -rf /` | Container and host | A destructive mistake |

**Where the rules live.** A rule in a file the agent can edit is only as strong as the agent's restraint. Where a CLI supports a **root-owned system location**, the image writes the container rules there at build time, so agents can't edit or remove them. Elsewhere the init script seeds the user-level file, as today.

| CLI | Location | Format and matching | Denies file reads? |
| :--- | :--- | :--- | :--- |
| Claude Code | `/etc/claude-code/managed-settings.json` (image, root-owned) for container rules; `.claude/settings.json` (repo) keeps only rules that also suit a host session | `permissions.deny`: `Bash(gh *)`, `Read(./.env)`. Without `*`, a rule matches the exact command. Deny rules hold in every mode, including `bypassPermissions` | Yes. `Read` also catches `cat`/`head`/`tail` when Claude can parse the command |
| Antigravity | `~/.gemini/antigravity-cli/settings.json` (seeded by the init script, as `AGY_MANAGED` today; agent-writable) | `command(gh)`, or `command(regex:…)` per token; `read_file(/abs/path)` | Yes, with absolute paths. Unconfirmed whether deny holds with `--dangerously-skip-permissions` |
| Codex | `~/.codex/rules/guards.rules` (seeded; agent-writable). A repo `.codex/rules/` loads only for trusted projects | `prefix_rule(pattern = ["gh"], decision = "forbidden")`, literal token prefixes with alternatives. Codex's source maps `forbidden` to a block regardless of `approval_policy` and `sandbox_mode`; checked on `main`, still to confirm on the pinned tag. `codex execpolicy check` verifies each rule | **No.** Read denies need Codex's sandbox, which `sandbox_mode = "danger-full-access"` turns off |
| Copilot CLI | `/etc/github-copilot/managed-settings.json` (image, root-owned) | `permissions.deny`: `Shell(gh *)`, `Read(/.env)`. Per-user and per-repo settings files have no deny key; `--deny-tool` flags last for one session only | Yes, through managed settings. Unconfirmed whether managed settings apply without a Copilot Enterprise plan and under `--allow-all`. If not, a launch wrapper passes `--deny-tool='shell(gh)' --deny-tool='shell(git push)'` |

**The host session.** The repo's `.claude/settings.json` also applies to a Claude session on the host, which may push and use `gh` with the human's login when asked (`AGENTS.md` §6). Family-wide container rules therefore go to the image's managed settings, not into the repo file.

**When a CLI isn't installed** (Copilot today), its configuration is still generated and tested, so installing it later is guarded from the first run (Decision D4).

**Drift test.** A bats test renders every format from the source and fails if a committed or seeded file differs, or if a CLI misses a rule its format can express. A rule that a format can't express is listed in the source with the reason, so gaps are visible instead of silent.

### 4.5 Rollout

Two phases, so the cheap part lands first:
1. **Shared deny list** (§4.4): the source file, the renderers, the drift test, the managed-settings files for Claude Code and Copilot, and the seeded `agy` and Codex rules. Needs one base-image bump, the first after `tpl-026`/`tpl-027` (0.2.5). It replaces `tpl-026`'s single `agy` rule with the generated set.
2. **Broker** (§4.3): Compose, the broker service, library changes, token migration, setup and docs. Needs a base-image bump and a one-time host step per project (moving the token).

### 4.6 Decisions for the Human Gate

| Id | Decision | Recommendation | Alternative |
| :--- | :--- | :--- | :--- |
| D1 | How to protect the token (§4.2) | C: broker sidecar under Docker Compose | A: deny lists only; B: second user in the dev container |
| D2 | How the broker gets the commits | Own bare mirror; `dev` pushes to it over the Compose network | Read the workspace `.git` read-only (rejected: tampered `.git/config` would run next to the token) |
| D3 | Where the broker's code comes from | Baked into the base image | A separate small image (one more image to pin and build) |
| D4 | CLIs that aren't installed | Render and test their rules anyway | Only when installed |
| D5 | Order | Shared deny list first, broker second | Both together |
| D6 | Agent identity (option D) | Later, as an upgrade path | Now, together with the broker |
| D7 | What the deny list names (§4.4) | Whole command families in the container (`gh`, `git push`), because prefix matching can't catch reordered flags | Specific spellings (`gh pr merge`, `git push --force`), as today |
| D8 | Where container rules live | Root-owned system locations where a CLI supports them (Claude Code, Copilot), seeded user files elsewhere (`agy`, Codex) | Seeded user files for all four (agents can edit them) |

## 5. Edge Cases & Failure Modes

| Scenario | Expected Behavior |
| :--- | :--- |
| Broker not running or unreachable | The library exits 3 with the host commands, as in Tier 0 |
| No token file on the host | The broker starts without one and answers every GitHub request with "no token"; recipes exit 3 |
| Agent pushes `main`, a tag or a force-update to the broker | The receive hook refuses with a message naming the allowed prefixes; nothing reaches GitHub |
| Agent calls the broker API for a merge or any unlisted endpoint | Refused and logged |
| Agent edits `scripts/agent-github.sh` to skip the broker | It has no token, so GitHub refuses any write |
| Agent edits the workspace copy of the broker code | Ignored: the broker runs the image's copy |
| Broker mirror diverges from GitHub (a human pushed from the host) | The broker fetches before every push and refuses non-fast-forward updates, so the recipe reports the conflict |
| A CLI's format can't express a rule (for example a read deny for Codex under `danger-full-access`) | The source lists it as not expressible for that CLI; the drift test passes and the gap is documented |
| Agent edits a seeded user-level rules file (`agy`, Codex) | Its rules are gone until the next container start re-seeds them. Only the root-owned locations hold; the broker and rulesets don't depend on either |
| Agent tries `bash -c 'gh pr merge 1'` or `env gh …` | No CLI rule catches it. With the broker the dev container has no token, so GitHub refuses the write |
| Copilot's managed settings don't apply (plan or mode) | The launch wrapper's `--deny-tool` flags apply instead; the live check in §8 decides which one the image ships |
| A CLI changes its rule format in a new version | The pinned version's format is tested; a version bump that breaks the renderer fails the drift test or the CLI's own check (`codex execpolicy check`) |
| Derived project without a token (Tier 0) | No token file, so the broker refuses GitHub writes; everything else works as today |
| VS Code credential forwarding still enabled on the host | `herdr-start` warns. The broker doesn't fix this hole (ADR-0010) |

## 6. Architecture & ADR Impact

* **New ADR-0013 (Proposed):** token broker sidecar and the shared deny list. It amends ADR-0012 Decision 2 (token delivery: from `.env` read by recipes to a host file read only by the broker) and ADR-0008 (moves the devcontainer to Docker Compose, which the egress proxy also needs). It also turns spec 0001 D1's soft merge boundary into a hard one for agents, though not for a leaked token (option D).
* **ADR-0005 tiers stay:** Tier 0 has no token file, Tier 2 has one in the broker.
* **Docs:** `README.md` ("Architecture at a Glance"), `explainer/index.html` (safety table, container chapter), `.env.example`, `AGENTS.md` §6 (the "never read `.env`" rule loses its main reason but stays), and the `work-task` and `herdr-orchestrate` skills only where they mention `.env`.
* **Derived projects:** `init-project` keeps the broker. Each project needs the one-time host step for the token file.

## 7. Acceptance Criteria

Phase 1, shared deny list:
* [ ] One source file lists every denied action. Claude Code's managed settings, the `agy` settings, Codex's rules and Copilot's configuration are generated from it.
* [ ] Claude Code's and Copilot's container rules are root-owned files in the image that `dev` can't change.
* [ ] The repo's `.claude/settings.json` holds only rules that also suit a host session.
* [ ] The drift test fails when any rendered file misses a rule its format can express, and passes when a rule is listed as not expressible for a CLI.
* [ ] `codex execpolicy check` reports `forbidden` for each rendered Codex rule.

Phase 2, broker:
* [ ] Inside the dev container, no file and no environment variable holds the GitHub token (checked by `herdr-start`).
* [ ] `just publish`, `pr-status`, `reopen`, `pick`, `cleanup-merged`, `sync-main` and `close-superseded` behave as before, through the broker.
* [ ] The broker refuses pushes outside `task/*`, `plan/*` and `fix/*`, force updates, tag updates, and every API call outside the allow list, and logs each refusal.
* [ ] Without a token, every recipe that needs GitHub exits 3 with host commands.
* [ ] `just check-template` passes.

## 8. Verification Plan

* **Phase 1:** bats tests for the renderers and the drift test; `codex execpolicy check` for every Codex rule; `bats tests/container-init.bats` for the seeded `agy` and Codex files; checks that the managed-settings files are root-owned and not writable by `dev`; a live check that each installed CLI, in the unattended mode the panes use, refuses `gh pr view 1` and `cat .env` (or, for Codex, that the read gap is listed). For Copilot, the same live check once installed decides between managed settings and the launch wrapper.
* **Phase 2:** bats tests for the library against a stub broker; tests for the broker's receive hook (allowed prefixes, fast-forward, tags, deletions) and API allow list against a stub GitHub; a live run like `tpl-025` (pick to ready PR, cleanup) through the broker; and from inside the dev container, checks that `grep -r` over the workspace, `env` and `/proc/*/environ` find no token, and that a direct `curl` to the GitHub API with no token can't write.
