# Spec 0002: Agent-Agnostic Guards (Shared Deny List, Agent Identity, Token Broker)

* **Status:** Approved (2026-12-27); Phase 1 implemented (2026-12-28, `tpl-032` to `tpl-034`); Phase 2 implemented (2026-12-30, `tpl-059` to `tpl-065`); Phase 3 not implemented yet, it waits for a trigger; amended 2026-12-28 while planning Phase 1 (§4.3: Claude Code's `.env` patterns, where the rendered files live) and 2026-12-29 while planning Phase 2 (§4.4, §4.8 D8: tag creation gets its own ruleset; §5: a branch the human pushed)
* **Date:** 2026-12-27
* **Related ADRs:** `docs/adr/0013-agent-agnostic-guards.md` (Accepted; amends ADR-0005, ADR-0012 Decision 8 and spec 0001 Decision D1), ADR-0002, ADR-0003, ADR-0008, ADR-0010, ADR-0012, ADR-0014 (spec 0003: Phase 2 is chosen per project)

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

**Effort (from the human's review, 2026-12-27):** each guard has to be worth its upkeep, and adding a fifth CLI one day has to stay a small, mechanical change.

## 2. Goals

* **Phase 1:** the per-CLI deny rules come from **one canonical list**, rendered into each CLI's format, in files agents can't edit wherever the CLI allows it. A test fails when one CLI misses a rule.
* **Phase 2,** in projects that declare the `approval` merge gate (spec 0003 §4.4): **no token the agents hold can merge** a PR into `main`. GitHub itself requires the human's approval, so the gate holds whatever CLI runs the agent, however it spells a command, and even if the token leaks.
* **Phase 3, when triggered (§4.5):** the token never enters the dev container, and agents can perform only an allow list of GitHub operations.
* Approving, deleting the repository, pushing to `main`, force-pushing and creating, moving or deleting tags stay impossible for agents, enforced outside the agent's process.
* The recipes (`just publish`, `pr-status`, `reopen`, `pick`, `cleanup-merged`, `sync-main`, `start-task`, `close-superseded`) keep their interface, envelopes and exit codes (spec 0001 §4.3).
* Adding a CLI stays a short checklist (§4.6).
* Tier 0 (no token) keeps working unchanged. Windows, macOS and Linux hosts with Docker Desktop keep working.

## 3. Non-Goals

* **Egress filtering.** The allowlisting proxy stays ADR-0008's upgrade path. Phase 3 moves the devcontainer to Docker Compose, which that proxy also needs; that move is one of Phase 3's triggers, not part of this spec's first two phases.
* **Protecting the CLIs' own OAuth logins** in `~/.claude`, `~/.codex` and `~/.gemini`. They stay readable by agents (ADR-0008).
* **Container escape** and attacks from the host.
* **Secrets other than the GitHub token.** A project that needs one is a Phase 3 trigger: it gets the broker pattern then.

## 4. Proposed Design

### 4.1 Layers

A guard is only as strong as the place it runs. This spec moves the important ones out of the agent's reach, one phase at a time:

| Layer | Agent-agnostic | Strength | What it stops |
| :--- | :--- | :--- | :--- |
| Server-side rulesets (`setup-github`) | Yes | Hard | Pushes to `main`, history rewrites, tag updates and deletions, merges without green checks |
| **Required human approval with a separate agent identity (Phase 2, §4.4; projects with the `approval` gate)** | Yes | Hard, even for a leaked token | Merges without the human's approval; creating tags |
| **Token broker (Phase 3, when triggered, §4.5)** | Yes | Hard against agents | Reading the token; any GitHub operation outside an allow list |
| Host VS Code settings (ADR-0010) | Yes | Hard while applied | Agents borrowing the human's credentials through VS Code |
| `.githooks/pre-push` | Yes | Soft (`--no-verify`) | Accidental pushes to `main` and force pushes |
| **Shared deny list, rendered per CLI (Phase 1, §4.3)** | Per CLI | Soft (literal matching) | Accidental destructive commands, by a benign agent |
| `AGENTS.md` §6 and skill HARD-GATEs | Yes | Soft (instructions) | Drift by a benign agent |

After Phase 2 the merge gate no longer depends on the deny list or on the token staying secret. After Phase 3 neither does the token. The deny list remains a guard against mistakes.

### 4.2 Options for the token and the merge gate (Decision D1)

* **A. Deny lists for all four CLIs only.** Cheap. But the token stays readable by any process, every rule is bypassable by a command spelling it doesn't name, and the merge gate stays soft. Phase 1 does this anyway, as the soft layer.
* **B. A second user inside the dev container.** A broker process runs as another user and owns the token file. Starting a process as another user needs root at container start (an entrypoint running as root, or `sudo`). That breaks the rootless design of ADR-0003 and ADR-0008, and VS Code's `overrideCommand` makes the entrypoint fragile. Rejected.
* **C. A broker sidecar container** (§4.5). The devcontainer moves to Docker Compose with a second service that alone holds the token and performs only allow-listed operations.
* **D. A separate agent identity with a required approval** (spec 0001 §4.7 option B, §4.4). Agents use their own GitHub account, and a ruleset requires the human's approval. GitHub enforces it server-side.

C and D are both agent-agnostic. They protect different things, at very different cost:

| | D: agent identity | C: broker |
| :--- | :--- | :--- |
| Merge gate | Hard on GitHub, even for a leaked token | Hard for agents; the broker refuses merges |
| Token readable by agents | Yes | No |
| What an agent can still do with the token | Push `task/*`, `plan/*` and `fix/*` branches, open, edit, comment on and close PRs, on the repositories the agent account can write to | Only the broker's allow list, on one configured repository |
| Changes in the repository | `setup-github` (one more ruleset, a tag rule), `publish`'s protection check, docs | Compose migration, a broker service (git smart HTTP, receive hook, mirror, typed API, log) in the base image, the library and its callers, docs |
| One-time host steps | Create the agent account once; per project: invite it, create its token, run `setup-github` | Per project: `broker-setup` |
| The human's routine | Approve the PR, then merge it, as today; the human's own PRs merge through an admin bypass on the approval ruleset only | Unchanged |
| Upkeep | GitHub settings | Broker code, its tests, and Compose on three host OSes |

**Recommendation: D as Phase 2, C designed now and built as Phase 3 when a trigger occurs.**
* D makes the gate that matters most, the merge into `main`, hard for a small fraction of C's cost.
* The token D leaves readable can still push agent branches and open PRs, but the human reviews every PR before it lands anyway.
* C's extra value is keeping that token, and future secrets, out of the container, plus the Compose layout that ADR-0008's proxy needs.

**Phase 3 triggers:**
* ADR-0008's egress proxy becomes necessary (it needs Compose anyway);
* a project needs another secret inside the container;
* agents start working with untrusted input (spec 0001 §4.10, ADR-0008);
* or the human decides a readable token is no longer acceptable.

**C and D combine.** With both, the broker could hold a GitHub App's private key instead of a token and mint short-lived, single-repository tokens (§4.4).

### 4.3 One deny list, rendered for every CLI (Phase 1)

**What all four CLIs have in common** (checked against their documentation, and for Codex against the installed `0.172.0`):
* They match a command by its leading words. Reordered flags slip through: a rule for `git push --force` doesn't catch `git push origin --force`, and `gh pr --repo x merge` isn't `gh pr merge`. Indirect forms (`bash -c '…'`, `env gh …`, a script) slip through too.
* Their own documentation calls command rules a convenience, not a security boundary.

So the deny list doesn't chase spellings. Inside the container it denies **whole command families** that `AGENTS.md` §6 already forbids there: agents run `just` recipes, and the recipes call `git push` and `gh` as child processes, which no CLI rule sees.

**Source.** One tracked file, `.agents/guards.json`, lists the denied actions once. The image's build context is `base-image/`, so the files rendered for the image are committed there, and the drift test compares them with the source:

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
| Claude Code | `/etc/claude-code/managed-settings.json` (image, root-owned) for container rules; `.claude/settings.json` (repo) keeps only rules that also suit a host session | `permissions.deny`. Each family gets both forms: `Bash(git push)` and `Bash(git push *)`, `Bash(gh)` and `Bash(gh *)`. Claude Code's documentation says the second form also matches the bare command; the explicit one costs nothing. Deny rules hold in every mode | Yes. Workers run in `.worktrees/task-<id>`. Patterns without a leading `//` are anchored at the current directory and don't reach the main checkout's `.env` above it, so the rules use `Read(//**/.env)`. An exception (`!`) doesn't reach `//` patterns, so instead of `.env.*` they list the usual names (`.env.local`, `.env.production`, …). `Read` rules also stop `cat`, `sed` and `grep` on the file when Claude can parse the command (tested with `2.1.358`), but not a recursive `grep` over its directory. `.env.example` stays readable because no pattern names it | `--dangerously-skip-permissions` (as `herdr-start` launches it) |
| Antigravity | `~/.gemini/antigravity-cli/settings.json` (seeded by the init script, as `AGY_MANAGED` today; agent-writable; no system location documented) | `command(gh)`, `command(git push)`, or `command(regex:…)` per token | `read_file(/abs/path)`, absolute paths only, no globs. The workspace path isn't known when the image is built, so the init script fills in the workspace path it gets as its argument at container start | `"toolPermission": "always-proceed"` with `"agentMode": "auto"`: `herdr-start` launches bare `agy`, there is no skip-permissions flag |
| Codex | `/etc/codex/requirements.toml` (image, root-owned), `[rules] prefix_rules` with `decision = "forbidden"`. The installed `0.172.0` binary references this file and its "Banned prefix_rules" section. If the live check shows it isn't enforced, the fallback is a seeded `~/.codex/rules/guards.rules` (agent-writable) | Literal token prefixes with alternatives. Codex's source maps `forbidden` to a block regardless of `approval_policy` and `sandbox_mode`; checked on `main`, to confirm on `0.172.0`. `codex execpolicy check` only reads `.rules` files, so the renderer also writes the same rules as a `.rules` file for the test. Codex loads `requirements.toml` at every start and refuses to run with an invalid one (tested), so the image build checks it with `codex features list` | **No.** Read denies need Codex's sandbox, which `sandbox_mode = "danger-full-access"` turns off. Listed as a gap | `approval_policy = "never"`, `sandbox_mode = "danger-full-access"` |
| Copilot CLI | `/etc/github-copilot/managed-settings.json` (image; GitHub requires a regular root-owned file, not group- or world-writable, no symlink). Per-user and per-repo settings files have no deny key; `--deny-tool` flags last for one session only | `permissions.deny`. **Schema unverified:** GitHub's reference page describes string rules such as `"Shell(rm -rf *)"`, but that came from a summary of the page, not its verbatim text, and a review of this spec reads it as structured objects. Settled against an installed, pinned Copilot CLI before its renderer is written. Deny rules combine across sources in the most restrictive direction; `permissions.disableBypassPermissionsMode` can also switch off `--allow-all`/`--yolo` | Yes, through managed settings, if the schema check confirms `Read` rules | `--allow-all` (the likely pane mode). Unconfirmed whether managed settings apply without a Copilot Enterprise plan. If they don't, a launch wrapper passes `--deny-tool='shell(gh)' --deny-tool='shell(git push)'` |

**The host session.** The repo's `.claude/settings.json` also applies to a Claude session on the host, which may push and use `gh` with the human's login when asked (`AGENTS.md` §6). Family-wide container rules therefore go to the image's managed settings, not into the repo file.

**When a CLI isn't installed** (Copilot today), its mechanism is researched and recorded in the table above, but its renderer isn't written yet. The source file stays CLI-agnostic, so the renderer is added together with the CLI, as one item of the checklist in §4.6, and verified against the version the image pins (Decision D3). Writing it now would freeze a format that no installed CLI can confirm.

**Drift test.** A bats test renders every format from the source and fails if a committed or seeded file differs, or if a CLI misses a rule its format can express. A rule that a format can't express is listed in the source with the reason, so gaps are visible instead of silent.

### 4.4 Agent identity with a required approval (option D, Phase 2)

**Chosen per project.** Phase 2 is the `approval` value of `github.merge_gate` in `.agenticwork.json` (spec 0003 §4.4). A project that declares `human` (the default) keeps a single account and a fine-grained token, as today, and `setup-github` and `publish` behave as before. Everything below applies to projects that declare `approval`.

**Identity.** A **machine user** is the recommended identity: a second GitHub account the human controls, which GitHub's terms allow for automation. A GitHub App would give short-lived tokens scoped to one repository, but minting them needs the App's private key. That key would then sit in the container, which is worse than a token, until the broker (Phase 3) holds it.

**Token.** Fine-grained tokens only cover repositories owned by the token's owner or by an organization it belongs to. As a collaborator on the human's personal repositories, the machine user therefore needs a classic token:
* **Scope:** `public_repo` for public repositories, `repo` for private ones. Never `workflow` (as today, workflow changes stay with the human, ADR-0012 Decision 2), `admin:*` or `delete_repo`.
* **Reach:** a classic token reaches every repository the machine user can write to, so it is invited only to projects run with agents.
* **Organizations:** if the human's projects move to an organization, a fine-grained token per project restores ADR-0002's per-project scope.
* **Expiry:** 90 days at most, as for today's token. GitHub allows classic tokens without an expiry, so `setup-github`'s instructions state the limit explicitly.
* **Status checks:** `public_repo` and `repo` also let the token set commit statuses. The required checks are pinned to the GitHub Actions app (`integration_id` 15368), so a status the token posts can't satisfy them.
* **Review comments:** `pr-status` shows only comments by the repository owner (`${repo%%/*}`), which stays the human, not the token's account.
* **To confirm** in the phase's first task: that the collaborator token can do everything the recipes do (push, PRs, ready, comments, failed-run logs, branch rules).

**Rulesets** (`setup-github`):
* **A new ruleset, "Human approval for main",** created only when the declared gate is `approval`, requires 1 approving review, with **dismiss stale approvals on push** and **require approval of the most recent push**. Without those two settings, an agent could push again after the human's approval and merge with its own token.
* **Its only bypass actor is the repository admin role, in "pull requests only" mode,** so the human's own PRs (plan PRs, host fixes) still merge. The existing rulesets keep no bypass actors, so the required checks still apply to every PR, the human's included.
* **The template gets a separate ruleset, `Tag creation`,** with only a `creation` rule for `refs/tags/base-image/v*` and `refs/tags/v*`, and an admin bypass in `always` mode, since tag rulesets have no pull requests and GitHub rejects `pull_request` mode there. The machine user isn't an admin, so only the human can create `base-image/v*` and `v*` tags. `Base image tags` and `Release tags` stay as they are, without a bypass: a bypass covers a whole ruleset, so adding one there would let an admin login, and an agents' token of the human's account under the `human` gate, move or delete a published tag. The release scripts rely on pushed tags being permanent. `setup-github` applies `Tag creation` in the template whatever the gate is. That closes spec 0001's tag-squatting risk. Derived projects have no tag ruleset and no base-image tags.
* The agent account can't approve its own PRs (GitHub refuses that), and as a collaborator with write access it can't change rulesets or settings.

**Recipes and docs.**
* **`publish`'s protection check** (`agh_verify_main_rules`), when the declared gate is `approval`, reads `rules/branches/main`, which returns every branch rule active on `main`, merged from all rulesets.
  * With `PRs for main` (0 approvals) and `Human approval for main` (1 approval), it gets two `pull_request` rules. It passes if **any** of them requires at least 1 approval with `dismiss_stale_reviews_on_push` and `require_last_push_approval`.
  * That endpoint doesn't show tag rulesets, so `publish` doesn't check the tag rule. `setup-github` verifies it when it writes it.
* **`setup-github`'s read-back** asserts the exact bypass list per ruleset, instead of today's empty list for all:

  | Ruleset | Expected bypass list |
  | :--- | :--- |
  | `PRs for main` | empty |
  | `Template checks for main` | empty |
  | `Human approval for main` | admin role, `pull_request` mode |
  | `Base image tags` | empty |
  | `Release tags` | empty |
  | `Tag creation` | admin role, `always` mode |
* The Tier 2 token in `.env` becomes the machine user's token. `pr-status`, `reopen` and `cleanup-merged` don't change.
* `AGENTS.md` §6, `README.md`, `explainer/index.html` and `setup-github`'s output describe the new routine: the human approves, then merges.
* Agents still never merge, even though after the human's approval GitHub would let them.

**What stays open.** The token remains readable inside the container, and with ADR-0008's open egress it can leave it. A leaked token can push agent branches and open or comment on PRs, but can't merge, approve or touch tags. Phase 3 closes that.

### 4.5 The broker (option C, Phase 3 when triggered)

This section is the design to build when a trigger in §4.2 occurs. Approving this spec approves the design, not its implementation, which starts with its own plan PR.

**Compose wiring.** Dev Containers expands its variables (`${localWorkspaceFolderBasename}`, `${devcontainerId}`, `${localEnv:…}`) only in `devcontainer.json`, never in a Compose file. Compose interpolates only host environment variables. On a Windows host even `~`/`HOME` aren't reliable. So the wiring keeps every project-specific value in `devcontainer.json` and needs no host path in the Compose file:
* `devcontainer.json` switches from `build` to `dockerComposeFile: docker-compose.yml`, `service: dev`, `runServices: ["dev", "broker"]`, and keeps `workspaceFolder`, `remoteUser`, `containerEnv` and today's five per-project named volumes under `mounts`. The workspace bind mount moves into `mounts` too: `source=${localWorkspaceFolder},target=/workspaces/${localWorkspaceFolderBasename},type=bind`. Dev Containers applies `mounts` to the Compose service through its generated override file. Because the volume names don't change, existing logins and git identities carry over. *To verify in the first Phase 3 task on Windows, macOS and Linux:* that `mounts` and `workspaceFolder` behave there as they do today.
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
| Create a PR and refresh its body (`pr create`, `api -X PATCH` on the PR with only `body`) | `publish` |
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

### 4.6 Adding a CLI

Everything that makes a guard hard is agent-agnostic and needs no change for a new CLI: the rulesets and required approval, the recipes, the pre-push hook through `/etc/gitconfig`, `AGENTS.md`, `.agents/skills/` and, in Phase 3, the broker. Adding a CLI touches six places, each a small, mechanical change:

1. `base-image/Dockerfile`: install and pin the CLI, pre-create its state directory, and write its root-owned system rule file if it has one.
2. `.devcontainer/devcontainer.json`: one per-project named volume for its login and state.
3. `base-image/agent-container-init.sh`: link the skills if the CLI doesn't read `.agents/skills` itself, seed its unattended defaults, and install its Herdr integration.
4. `scripts/herdr-start.sh`: one line in `agent_cmd()`.
5. The deny-list renderer for its format, registered in the drift test, with every rule the format can't express listed in the source.
6. `.github/workflows/base-image.yml`: add the binary to the version and volume-isolation checks.

**The one external dependency is Herdr.** Any CLI runs in a Herdr pane, but `herdr agent wait --until idle` and the handoff envelopes rely on Herdr recognising the CLI's state. A CLI that Herdr doesn't support yet can still be a Worker or Reviewer only once that integration exists.

Copilot CLI follows this checklist when it's added. §4.3 already records its rule mechanism.

### 4.7 Rollout

1. **Phase 1, shared deny list** (§4.3): the source file, the renderers for Claude Code, Codex and `agy`, the drift test, the system rule files, and the seeded `agy` rules. Needs one base-image bump, the first after `tpl-026`/`tpl-027` (0.2.5). It replaces `tpl-026`'s single `agy` rule with the generated set.
2. **Phase 2, agent identity** (§4.4), as the `approval` gate of spec 0003 (after its config file): `setup-github`, `publish`'s protection check and the docs; no base-image bump. One-time host steps, per project that declares `approval`: create the machine user (once), invite it, create its token and put it in `.env`, run `setup-github`. The template itself switches to `approval` in this phase's live run.
3. **Phase 3, broker** (§4.5), only when a trigger in §4.2 occurs, with its own plan PR. Its first task is a spike that checks the Compose wiring (`mounts`, `workspaceFolder`, project-scoped volumes, `broker-setup` through `docker exec`) on a Windows host, and on macOS or Linux where available.

### 4.8 Decisions for the Human Gate

| Id | Decision | Recommendation | Alternative |
| :--- | :--- | :--- | :--- |
| D1 | How to harden the token and the merge gate (§4.2) | Phase 2: D, agent identity with a required approval. C, the broker, designed now and built as Phase 3 when a trigger occurs | C now, before or instead of D; A, deny lists only |
| D2 | Order | Deny list, then agent identity, then the broker when triggered | Deny list and identity together |
| D3 | CLIs that aren't installed (Copilot) | Record the mechanism now; write the renderer when the CLI is added (§4.6) | Render and test now against an unverified format |
| D4 | What the deny list names (§4.3) | Whole command families in the container (`gh`, `git push`), in bare and argument form, because prefix matching can't catch reordered flags | Specific spellings (`gh pr merge`, `git push --force`), as today |
| D5 | Where container rules live | Root-owned system files where a CLI supports them (Claude Code, Codex, Copilot), seeded user files elsewhere (`agy`) | Seeded user files for all (agents can edit them) |
| D6 | Agent identity type (§4.4) | Machine user with a classic token, invited only to agent-run projects | GitHub App (its key needs the broker); move the projects to an organization for fine-grained tokens |
| D7 | The human's own PRs under the approval rule | Admin bypass, "pull requests only", on the approval ruleset alone | No bypass, which needs a second human reviewer |
| D8 | Tag creation (template only) | Own ruleset `Tag creation` with a `creation` rule for both tag patterns, admin bypass in `always` mode; the existing tag rulesets keep no bypass (amended 2026-12-29) | Leave it to Phase 3's broker |
| D9 | (Phase 3) How the broker gets the commits | Own bare mirror; `dev` pushes to it over the Compose network | Read the workspace `.git` read-only (rejected: a tampered `.git/config` would run next to the token) |
| D10 | (Phase 3) Where the broker's code comes from | Baked into the base image, built through the same `build:` section as `dev` (one pin) | A separate small image |
| D11 | (Phase 3) Where the token and `owner/repo` live | A named volume mounted only into `broker`, filled by `broker-setup` through `docker exec` | A host directory mounted read-only (not portable to Windows, must exist before start-up) |
| D12 | (Phase 3) How the library talks to the broker | Typed functions and `(op, args)` payloads; callers change mechanically | Keep `agh_gh` and translate `gh` argument lists (brittle) |
| D13 | Which projects get Phase 2 | Those that declare `merge_gate: "approval"` (spec 0003); `human` stays the default, `approval` is recommended for public or shared projects | Every project (needs a second account before the first publish) |

## 5. Edge Cases & Failure Modes

| Scenario | Expected Behavior |
| :--- | :--- |
| (Phase 3) Broker not running or unreachable | The library exits 3 with the host commands, as in Tier 0 |
| (Phase 3) `broker-secrets` volume empty (Tier 0, or before `broker-setup`) | The broker starts and answers every GitHub request with "not configured"; recipes exit 3 |
| (Phase 3) Agent pushes `main`, a tag or a force-update to the broker | The receive hook refuses with a message naming the allowed prefixes; nothing reaches GitHub |
| (Phase 3) Agent asks the broker for another repository | Impossible: requests carry no repository, and the broker uses only the `owner/repo` from its volume |
| (Phase 3) Agent calls the broker API for a merge or any unlisted operation, or with arguments that don't validate | Refused and logged |
| (Phase 3) `cleanup-merged` deletes a branch that moved since the merge | The expected SHA doesn't match; the broker refuses, and the branch stays (spec 0001's SHA check) |
| (Phase 3) Agent edits `scripts/agent-github.sh` to skip the broker | It has no token, so GitHub refuses any write |
| (Phase 3) Agent edits the workspace copy of the broker code | Ignored: the broker runs the image's copy |
| (Phase 3) Broker mirror diverges from GitHub (a human pushed from the host) | The broker fetches before every push and refuses non-fast-forward updates, so the recipe reports the conflict |
| (Phase 3) `.env` still has an old `GH_TOKEN=` line after migration | `herdr-start` refuses to start and names the line to delete |
| A CLI's format can't express a rule (for example a read deny for Codex under `danger-full-access`) | The source lists it as not expressible for that CLI; the drift test passes and the gap is documented |
| Agent edits a seeded user-level rules file (`agy`, or Codex if `requirements.toml` isn't enforced) | Its rules are gone until the next container start re-seeds them. Only the root-owned locations hold; the broker and rulesets don't depend on either |
| Agent tries `bash -c 'gh pr merge 1'` or `env gh …` | No CLI rule catches it. After Phase 2, GitHub refuses the merge without the human's approval; after Phase 3 the container has no token at all |
| Agent pushes to its branch after the human approved, then tries to merge | The push dismisses the approval and the last push needs a new one; GitHub refuses the merge |
| Agent tries to approve its own PR | GitHub refuses: an author can't approve their own PR |
| Agent creates a `base-image/v*` or `v*` tag in the template | The `Tag creation` ruleset refuses it (Phase 2) |
| The human's login moves or deletes a published `base-image/v*` or `v*` tag | Refused as today: `Base image tags` and `Release tags` have no bypass |
| The human pushes an agent's branch, for example because it changes a workflow file | The human's approval doesn't count for their own last push, so they merge through the bypass; the required checks still apply |
| A project declares `human` (spec 0003) | No approval ruleset, no machine user; `publish` checks today's rules only. The merge gate stays soft, as before Phase 2 |
| A bypass actor is added or removed on a ruleset by hand | `setup-github`'s read-back reports the difference from the expected list; `publish` only notices if the approval rule itself is gone |
| The human merges their own plan PR | The admin bypass on the approval ruleset lets it through; the required checks still apply |
| Classic token can't do one of the recipes' operations | Found by the first Phase 2 task; that operation exits 3 with the host commands until solved |
| Copilot's managed settings don't apply (plan or mode), or its schema differs from the docs | The launch wrapper's `--deny-tool` flags apply instead; the schema check and the live check in §8 decide which one the image ships |
| A CLI changes its rule format in a new version | The pinned version's format is tested; a version bump that breaks the renderer fails the drift test or the CLI's own check (`codex execpolicy check`) |
| VS Code credential forwarding still enabled on the host | `herdr-start` warns. The broker doesn't fix this hole (ADR-0010) |

## 6. Architecture & ADR Impact

* **New ADR-0013 (Proposed):** the shared deny list (Phase 1) and the agent identity with a required approval (Phase 2), with the broker recorded as the designed Phase 3 and its triggers. It:
  * amends ADR-0005 and ADR-0012 Decision 2: the Tier 2 token belongs to the machine user;
  * amends ADR-0012 Decision 8 and spec 0001 Decision D1: the merge gate becomes hard, option B;
  * closes spec 0001's tag-squatting risk.
  * **Phase 3, when built,** amends ADR-0012 Decision 2 again (token in the broker's volume) and ADR-0008 (Compose layout).
* **ADR-0005 tiers stay:** Tier 0 has no token, and Tier 2's token is the machine user's in projects with the `approval` gate. ADR-0014 makes Phase 2 a per-project choice (spec 0003).
* **Docs:** `README.md` ("Architecture at a Glance"), `explainer/index.html` (safety table, the human's routine), `.env.example`, `AGENTS.md` §3 and §6 (the human approves and merges), and `setup-github`'s instructions.
* **Derived projects:** `just init-project` keeps the deny list, its renderers and the approval ruleset. As for spec 0001, it deletes this spec and the `template-*.json` rulesets, the tag ruleset included. A project that declares `approval` needs the Phase 2 host steps once, and `setup-github` creates its rulesets.

## 7. Acceptance Criteria

Phase 1, shared deny list:
* [x] One CLI-agnostic source file lists every denied action. Claude Code's managed settings, Codex's requirements (or its fallback rules file) and the `agy` settings are generated from it.
* [x] Claude Code's rules deny the bare and the argument forms of each command family, and `Read` rules cover the main checkout's `.env` from inside a worktree too, while `.env.example` stays readable.
* [x] The `agy` rules carry the container's absolute workspace path, substituted at container start.
* [x] The system rule files are root-owned regular files in the image that `dev` can't change.
* [x] The repo's `.claude/settings.json` holds only rules that also suit a host session.
* [x] The drift test fails when any rendered file misses a rule its format can express, and passes when a rule is listed as not expressible for a CLI.
* [x] `codex execpolicy check` reports `forbidden` for each rendered Codex rule.

Phase 2, agent identity:
* [x] With `merge_gate: "approval"`, `setup-github` creates the approval ruleset (1 approval, stale approvals dismissed, last push approved, admin bypass in `pull_request` mode). In the template it creates the `Tag creation` ruleset (admin bypass in `always` mode) whatever the gate is. Its read-back checks the exact bypass list of every ruleset.
* [x] With `approval`, `publish` refuses to push unless at least one `pull_request` rule on `main` requires an approval with both push settings. With `human`, it checks today's rules only.
* [x] `setup-github`'s token instructions name the classic scopes and the 90-day expiry.
* [x] A PR opened by the machine user can't be merged until the human approves it, and an agent push after the approval dismisses it.
* [x] The human's own PRs still merge, with every required check.
* [ ] The recipes work end to end with the machine user's token (a live run like `tpl-025`). Open: `just reopen` and `just close-superseded` have not run with it yet (`tpl-065`, follow-up).
* [x] `just check-template` passes.

Phase 3, broker (when built):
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
  * bats tests for `setup-github`'s new ruleset payloads and per-ruleset bypass read-back, and for `publish`'s protection check with one, two or no qualifying `pull_request` rules;
  * a live run: the machine user publishes a PR, a merge attempt with its token fails, an agent push after approval dismisses the approval, the human approves and merges, and the human merges a plan PR through the bypass;
  * attempts to create a `base-image/v*` and a `v*` tag with the machine user's token fail.
* **Phase 3:**
  * the Compose spike on Windows (§4.7);
  * bats tests for the library against a stub broker;
  * tests for the broker's receive hook (allowed prefixes, fast-forward, tags, deletions with the expected SHA) and its API allow list against a stub GitHub;
  * a live run like `tpl-025` (pick to ready PR, cleanup) through the broker;
  * from inside the dev container: `env` and `/proc/*/environ` show no token, and a direct `curl` to the GitHub API without a token can't write.
