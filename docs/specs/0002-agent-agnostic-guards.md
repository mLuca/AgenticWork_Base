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

**Compose wiring.** Dev Containers expands its variables (`${localWorkspaceFolderBasename}`, `${devcontainerId}`, `${localEnv:…}`) only in `devcontainer.json`, never in a Compose file. Compose interpolates only host environment variables. On a Windows host even `~`/`HOME` aren't reliable. So the wiring keeps every project-specific value in `devcontainer.json` and needs no host path in the Compose file:
* `devcontainer.json` switches from `build` to `dockerComposeFile: docker-compose.yml`, `service: dev`, `runServices: ["dev", "broker"]`, and keeps `workspaceFolder`, `remoteUser`, `containerEnv` and today's five per-project named volumes under `mounts`. The workspace bind mount moves into `mounts` too: `source=${localWorkspaceFolder},target=/workspaces/${localWorkspaceFolderBasename},type=bind`. Dev Containers applies `mounts` to the Compose service through its generated override file. Because the volume names don't change, existing logins and git identities carry over. *To verify in the first Phase 2 task on Windows, macOS and Linux:* that `mounts` and `workspaceFolder` behave there as they do today.
* `.devcontainer/docker-compose.yml` defines only the two services and the broker's two named volumes. Compose prefixes those volumes with the project name that Dev Containers sets (`<folder>_devcontainer`), so they're per project without any variable. The workspace is never mounted into `broker`.
* **One image pin.** `broker` has the same `build:` section as `dev` (`.devcontainer/Dockerfile`, `BASE_IMAGE_TAG`), so it reuses the cached build and no second pin can drift. It only differs in `command:` and `user:`.
* **Hardening of `broker`:** `read_only: true` with a `tmpfs` for `/tmp`, `cap_drop: [ALL]`, `security_opt: ["no-new-privileges:true"]`, a non-root user, and no Docker socket. Its only writable paths are its two volumes.

**Where the token and the repository name come from.** A host path that may be missing would either fail start-up (a Compose `secrets:` file) or make Docker create an empty directory in its place (a single-file bind mount). So the token lives in a **named volume**, `broker-secrets`, mounted only into `broker`:
* The human fills it from the host once per project, with a command that `just setup-github` prints, for example `docker exec -it <project>_devcontainer-broker-1 broker-setup`. That command prompts for the repository (`owner/repo`) and the token (hidden input) and writes both into the volume. `broker-setup --clear` empties it. It works the same in PowerShell, Terminal or any Linux shell, and needs no host path.
* Agents can't reach the volume. They have no Docker socket, and the volume isn't mounted in `dev`.
* An empty volume is Tier 0. The broker starts, answers every GitHub request with "not configured", and the recipes exit 3.
* **`owner/repo` is trusted only from that volume.** The broker never takes a repository name or URL from `dev`. Every push and API call goes to the configured repository, so a prompt-injected agent can't point the token at another repository it can write to.
* `.env` no longer holds `GH_TOKEN`. The first time it runs, `broker-setup` tells the human to delete the old line.

**Git transport.** The broker never reads the workspace's `.git`, because agents can put commands into `.git/config` (`core.fsmonitor`, `credential.helper` and others, ADR-0008) that would then run where the token is. It keeps its own bare mirror in the second volume, `broker-state`, together with its log:
* `dev` pushes to the broker with plain `git push` over smart HTTP to `http://broker:<port>/repo.git`, with no credentials on the internal network. The broker's receive hook accepts only `task/*`, `plan/*` and `fix/*` branches, fast-forward only, and refuses every `refs/tags/*` update. Before accepting, it fetches the ref from GitHub. It then pushes the ref from its mirror to GitHub with the token.
* **Deletions keep the SHA check** of `cleanup-merged` (spec 0001 §4.3). The library sends the expected SHA, the hook compares it with the old value of the ref, and the broker deletes on GitHub with `--force-with-lease=<ref>:<sha>`. It deletes only `task/*`, `plan/*` and `fix/*` refs.
* **Remote-tracking refs.** A push to the broker URL doesn't update `refs/remotes/origin/<branch>` in `dev` by itself. After a successful push or delete, `agh_push` updates or deletes that ref explicitly, so `pr-status`, `pick` and `cleanup-merged` see the same state as today.
* Workflow files: the token has no Workflows permission (ADR-0012 Decision 2), so GitHub rejects such pushes. The broker passes that rejection back, and the recipe exits 3 with the host commands, as today.
* Fetching a private repository goes through the broker's mirror. A public repository is still fetched directly, without a token.
* **Tag squatting closed for agents.** Because the hook refuses every tag, spec 0001's remaining risk is gone for anything going through the broker: an agent creating a bogus `base-image/v*` tag that the tag ruleset would then protect.

**API allow list.** The broker exposes a small HTTP API on the Compose network. It accepts **typed operations with validated arguments**, not `gh` command lines. Each operation maps to exactly one `gh` call the recipes make today:

| Operation | Used by |
| :--- | :--- |
| List and view PRs (`pr list`, `pr view`) | `publish`, `pr-status`, `reopen`, `pick`, `cleanup-merged`, `close-superseded` |
| Create and edit a PR (`pr create`, `pr edit`) | `publish` |
| Mark ready, mark draft (`pr ready`, `pr ready --undo`) | `pr-status`, `reopen` |
| Comment and close (`pr comment`, `pr close`) | `reopen`, `close-superseded` |
| Failed-run logs (`run view --log-failed`) | `pr-status` |
| Read branch rules, required checks, matching refs, PR review comments | `publish`, `pr-status`, `cleanup-merged` |

Everything else is refused: merge, approve, review, repository settings, rulesets, releases, tags, Actions, and any other endpoint. Every request and its result go to an append-only log in the broker's volume, which the human can read and agents can't change.

**Recipe changes.**
* **The library.** `scripts/agent-github.sh` replaces the free-form `agh_gh` with one typed function per operation: `agh_pr_list`, `agh_pr_view`, `agh_pr_create`, `agh_pr_edit`, `agh_pr_ready`, `agh_pr_comment`, `agh_pr_close`, `agh_run_failed_logs`, `agh_branch_rules` and `agh_pr_review_comments`.
  * Each one sends an `(op, args)` payload that the broker validates field by field.
  * The output filtering that callers pass to `gh --jq` today moves to `jq` in the library, on the broker's JSON reply.
  * `agh_load_token`, `_agh_git_with_token`, `agh_push` and `agh_fetch` talk to the broker instead of reading `.env`.
* **The callers.** The calls in `scripts/agent-flow.sh` and `scripts/agent-pr.sh` change mechanically, about 15 of them, to the typed functions.
* **What stays the same.** Recipes keep their names, arguments, envelopes and exit codes. Parsing arbitrary `gh` argument lists back into API calls was considered and rejected as brittle.
* **No broker or no token.** When the broker isn't reachable or has no token, the library returns exit code 3 with the host commands, which is exactly Tier 0.

**Setup and checks.** `just setup-github` prints the `broker-setup` command instead of the `.env` instructions. `herdr-start`'s self-test adds two quick checks:
* `GH_TOKEN` and `GITHUB_TOKEN` aren't set in the dev container's environment;
* the main checkout's `.env` has no uncommented `GH_TOKEN=` line.

It doesn't search the workspace recursively, which would be slow and would hit `.env.example`, docs and tests.

ADR-0010's host VS Code settings become a documented precondition, and `just herdr-start` warns when VS Code's credential channel is still reachable.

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

| CLI | Location | Format and matching | Denies file reads? | Unattended mode to test under |
| :--- | :--- | :--- | :--- | :--- |
| Claude Code | `/etc/claude-code/managed-settings.json` (image, root-owned) for container rules; `.claude/settings.json` (repo) keeps only rules that also suit a host session | `permissions.deny`. `Bash(git push *)` doesn't match a bare `git push` (which pushes the current branch), so each family gets both forms: `Bash(git push)` and `Bash(git push *)`, `Bash(gh)` and `Bash(gh *)`. Deny rules hold in every mode | Yes. Workers run in `.worktrees/task-<id>`, where `./.env` points at the worktree, so the rules use `Read(**/.env)` and `Read(**/.env.*)`. `Read` also catches `cat`/`head`/`tail` when Claude can parse the command. `.env.example` must stay readable: the live check confirms the rendered patterns allow it | `--dangerously-skip-permissions` (as `herdr-start` launches it) |
| Antigravity | `~/.gemini/antigravity-cli/settings.json` (seeded by the init script, as `AGY_MANAGED` today; agent-writable; no system location documented) | `command(gh)`, `command(git push)`, or `command(regex:…)` per token | `read_file(/abs/path)`, absolute paths only, no globs. The workspace path isn't known when the image is built, so the init script substitutes it from `HERDR_WORKSPACE` at container start | `"toolPermission": "always-proceed"` with `"agentMode": "auto"`: `herdr-start` launches bare `agy`, there is no skip-permissions flag |
| Codex | `/etc/codex/requirements.toml` (image, root-owned), `[rules] prefix_rules` with `decision = "forbidden"`. The installed `0.172.0` binary references this file and its "Banned prefix_rules" section. If the live check shows it isn't enforced, the fallback is a seeded `~/.codex/rules/guards.rules` (agent-writable) | Literal token prefixes with alternatives. Codex's source maps `forbidden` to a block regardless of `approval_policy` and `sandbox_mode`; checked on `main`, to confirm on `0.172.0`. `codex execpolicy check` only reads `.rules` files, so the renderer also writes the same rules as a `.rules` file for the test | **No.** Read denies need Codex's sandbox, which `sandbox_mode = "danger-full-access"` turns off. Listed as a gap | `approval_policy = "never"`, `sandbox_mode = "danger-full-access"` |
| Copilot CLI | `/etc/github-copilot/managed-settings.json` (image; GitHub requires a regular root-owned file, not group- or world-writable, no symlink). Per-user and per-repo settings files have no deny key; `--deny-tool` flags last for one session only | `permissions.deny`. **Schema unverified:** GitHub's reference page describes string rules such as `"Shell(rm -rf *)"`, but that came from a summary of the page, not its verbatim text, and a review of this spec reads it as structured objects. Settled against an installed, pinned Copilot CLI before its renderer is written. Deny rules combine across sources in the most restrictive direction; `permissions.disableBypassPermissionsMode` can also switch off `--allow-all`/`--yolo` | Yes, through managed settings, if the schema check confirms `Read` rules | `--allow-all` (the likely pane mode). Unconfirmed whether managed settings apply without a Copilot Enterprise plan. If they don't, a launch wrapper passes `--deny-tool='shell(gh)' --deny-tool='shell(git push)'` |

**The host session.** The repo's `.claude/settings.json` also applies to a Claude session on the host, which may push and use `gh` with the human's login when asked (`AGENTS.md` §6). Family-wide container rules therefore go to the image's managed settings, not into the repo file.

**When a CLI isn't installed** (Copilot today), its rules are rendered and tested as soon as its format has been verified against a pinned version of that CLI, so installing it later is guarded from the first run (Decision D4). Until then the source marks the CLI as "format unverified" and the drift test doesn't freeze a format that the CLI might ignore.

**Drift test.** A bats test renders every format from the source and fails if a committed or seeded file differs, or if a CLI misses a rule its format can express. A rule that a format can't express is listed in the source with the reason, so gaps are visible instead of silent.

### 4.5 Rollout

Two phases, so the cheap part lands first:
1. **Shared deny list** (§4.4): the source file, the renderers, the drift test, the system files for Claude Code and Codex, the seeded `agy` rules, and Copilot once its schema is verified. Needs one base-image bump, the first after `tpl-026`/`tpl-027` (0.2.5). It replaces `tpl-026`'s single `agy` rule with the generated set.
2. **Broker** (§4.3): Compose, the broker service, library changes, token migration, setup and docs. Its first task is a spike that checks the Compose wiring (`mounts`, `workspaceFolder`, project-scoped volumes, `broker-setup` through `docker exec`) on a Windows host, and on macOS or Linux where available. Needs a base-image bump and a one-time host step per project (`broker-setup`).

### 4.6 Decisions for the Human Gate

| Id | Decision | Recommendation | Alternative |
| :--- | :--- | :--- | :--- |
| D1 | How to protect the token (§4.2) | C: broker sidecar under Docker Compose | A: deny lists only; B: second user in the dev container |
| D2 | How the broker gets the commits | Own bare mirror; `dev` pushes to it over the Compose network | Read the workspace `.git` read-only (rejected: tampered `.git/config` would run next to the token) |
| D3 | Where the broker's code comes from | Baked into the base image, built through the same `build:` section as `dev` (one pin) | A separate small image (one more image to pin and build) |
| D4 | CLIs that aren't installed | Render and test their rules once the format is verified against a pinned version | Only when installed |
| D5 | Order | Shared deny list first, broker second | Both together |
| D6 | Agent identity (option D) | Later, as an upgrade path | Now, together with the broker |
| D7 | What the deny list names (§4.4) | Whole command families in the container (`gh`, `git push`), because prefix matching can't catch reordered flags | Specific spellings (`gh pr merge`, `git push --force`), as today |
| D8 | Where container rules live | Root-owned system locations where a CLI supports them (Claude Code, Codex, Copilot), seeded user files elsewhere (`agy`) | Seeded user files for all four (agents can edit them) |
| D9 | Where the token and `owner/repo` live | A named volume mounted only into `broker`, filled by `broker-setup` through `docker exec` from the host | A host directory mounted read-only (needs a host path in the Compose file, which isn't portable to Windows, and must exist before start-up) |
| D10 | How the library talks to the broker API | Typed functions and `(op, args)` payloads; callers change mechanically | Keep `agh_gh` and translate `gh` argument lists in the library (brittle) |

## 5. Edge Cases & Failure Modes

| Scenario | Expected Behavior |
| :--- | :--- |
| Broker not running or unreachable | The library exits 3 with the host commands, as in Tier 0 |
| `broker-secrets` volume empty (Tier 0, or before `broker-setup`) | The broker starts and answers every GitHub request with "not configured"; recipes exit 3 |
| Agent pushes `main`, a tag or a force-update to the broker | The receive hook refuses with a message naming the allowed prefixes; nothing reaches GitHub |
| Agent asks the broker for another repository | Impossible: requests carry no repository, and the broker uses only the `owner/repo` from its volume |
| Agent calls the broker API for a merge or any unlisted operation, or with arguments that don't validate | Refused and logged |
| `cleanup-merged` deletes a branch that moved since the merge | The expected SHA doesn't match; the broker refuses, and the branch stays (spec 0001's SHA check) |
| Agent edits `scripts/agent-github.sh` to skip the broker | It has no token, so GitHub refuses any write |
| Agent edits the workspace copy of the broker code | Ignored: the broker runs the image's copy |
| Broker mirror diverges from GitHub (a human pushed from the host) | The broker fetches before every push and refuses non-fast-forward updates, so the recipe reports the conflict |
| `.env` still has an old `GH_TOKEN=` line after migration | `herdr-start` refuses to start and names the line to delete |
| A CLI's format can't express a rule (for example a read deny for Codex under `danger-full-access`) | The source lists it as not expressible for that CLI; the drift test passes and the gap is documented |
| Agent edits a seeded user-level rules file (`agy`, or Codex if `requirements.toml` isn't enforced) | Its rules are gone until the next container start re-seeds them. Only the root-owned locations hold; the broker and rulesets don't depend on either |
| Agent tries `bash -c 'gh pr merge 1'` or `env gh …` | No CLI rule catches it. With the broker the dev container has no token, so GitHub refuses the write |
| Copilot's managed settings don't apply (plan or mode), or its schema differs from the docs | The launch wrapper's `--deny-tool` flags apply instead; the schema check and the live check in §8 decide which one the image ships |
| A CLI changes its rule format in a new version | The pinned version's format is tested; a version bump that breaks the renderer fails the drift test or the CLI's own check (`codex execpolicy check`) |
| VS Code credential forwarding still enabled on the host | `herdr-start` warns. The broker doesn't fix this hole (ADR-0010) |

## 6. Architecture & ADR Impact

* **New ADR-0013 (Proposed):** token broker sidecar and the shared deny list. It amends ADR-0012 Decision 2 (token delivery: from `.env` read by recipes to a volume read only by the broker) and ADR-0008 (moves the devcontainer to Docker Compose, which the egress proxy also needs). It also:
  * turns spec 0001 D1's soft merge boundary into a hard one for agents, though not for a leaked token (option D);
  * closes spec 0001's tag-squatting risk for agents.
* **ADR-0005 tiers stay:** Tier 0 has an empty `broker-secrets` volume, Tier 2 a filled one.
* **Docs:** `README.md` ("Architecture at a Glance"), `explainer/index.html` (safety table, container chapter), `.env.example`, `AGENTS.md` §6 (the "never read `.env`" rule loses its main reason but stays), and the `work-task` and `herdr-orchestrate` skills only where they mention `.env`.
* **Derived projects:** `init-project` keeps the broker. Each project needs the one-time `broker-setup` step.

## 7. Acceptance Criteria

Phase 1, shared deny list:
* [ ] One source file lists every denied action. Claude Code's managed settings, Codex's requirements (or its fallback rules file), the `agy` settings and, once its schema is verified, Copilot's managed settings are generated from it.
* [ ] Claude Code's rules deny the bare and the argument forms of each command family, and `Read` rules cover `.env` files in worktrees too, while `.env.example` stays readable.
* [ ] The `agy` rules carry the container's absolute workspace path, substituted at container start.
* [ ] The system rule files are root-owned regular files in the image that `dev` can't change.
* [ ] The repo's `.claude/settings.json` holds only rules that also suit a host session.
* [ ] The drift test fails when any rendered file misses a rule its format can express, and passes when a rule is listed as not expressible for a CLI.
* [ ] `codex execpolicy check` reports `forbidden` for each rendered Codex rule.

Phase 2, broker:
* [ ] `herdr-start` refuses to start while `GH_TOKEN` or `GITHUB_TOKEN` is set in the dev container or the main checkout's `.env` has an uncommented `GH_TOKEN=` line.
* [ ] The broker service is `read_only`, drops all capabilities, sets `no-new-privileges`, runs as a non-root user, and is built from the same `build:` section as `dev`.
* [ ] `just publish`, `pr-status`, `reopen`, `pick`, `cleanup-merged`, `sync-main` and `close-superseded` behave as before, through the broker, including the remote-tracking refs and the SHA-checked deletion.
* [ ] The broker refuses pushes outside `task/*`, `plan/*` and `fix/*`, force updates, every tag update, and every API call outside the allow list or with invalid arguments, and logs each refusal.
* [ ] An empty `broker-secrets` volume makes every recipe that needs GitHub exit 3 with host commands.
* [ ] `just check-template` passes.

## 8. Verification Plan

* **Phase 1:**
  * bats tests for the renderers and the drift test;
  * `codex execpolicy check` for every Codex rule;
  * `bats tests/container-init.bats` for the seeded `agy` file and its path substitution;
  * checks that the system files are root-owned regular files that `dev` can't write.
  * **Live check,** for each installed CLI in the unattended mode the table names:
    * it refuses `git push`, `gh pr view 1` and `cat .env`;
    * Codex picks up `/etc/codex/requirements.toml`;
    * Claude reads `.env.example` but not `.env` from inside a worktree.
  * **Copilot,** in a scratch container: install the version to pin and settle its managed-settings schema before its renderer is written.
* **Phase 2:**
  * the Compose spike on Windows (§4.5);
  * bats tests for the library against a stub broker;
  * tests for the broker's receive hook (allowed prefixes, fast-forward, tags, deletions with the expected SHA) and its API allow list against a stub GitHub;
  * a live run like `tpl-025` (pick to ready PR, cleanup) through the broker;
  * from inside the dev container: `env` and `/proc/*/environ` show no token, and a direct `curl` to the GitHub API without a token can't write.
