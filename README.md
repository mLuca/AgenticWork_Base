# AgenticWork Base

A reusable, agent-agnostic project template and DevContainer base for structured, multi-agent software development.

## Architecture at a Glance

| Pillar | Implementation |
| :--- | :--- |
| **1. Isolation** | Layered DevContainer (`base-image/Dockerfile` → `.devcontainer/Dockerfile`) with **per-project** CLI state volumes, no runtime `sudo`, and `no-new-privileges`. It keeps agents away from the host filesystem outside the project and from other projects' code and credentials. It does **not** block outbound network egress (an agent can exfiltrate this project's code and its per-project tokens), and it does **not** stop a hijacked agent from tampering with the bind-mounted `.git/config` or `.git/hooks/`, which then execute on the **host** the next time you run `git` there. See [ADR-0008](./docs/adr/0008-outbound-network-egress-and-mitigations.md) for the mitigations and the [incident runbook](./docs/adr/0008-outbound-network-egress-and-mitigations.md#decision) (Decision 3) |
| **2. Engineering Discipline** | Commit-pinned, curated `obra/superpowers` craft skills installed globally in the base image (TDD, debugging, verification, brainstorming, worktrees) |
| **3. Multi-Agent Orchestration** | [Herdr](https://herdr.dev) hosting independent Worker & Reviewer panes (the Reviewer works in an isolated container-local clone; a 3-round circuit breaker bounds the loop) |
| **4. Durable Design Memory** | Git-tracked `docs/architecture.md`, append-only `docs/adr/`, and feature `docs/specs/` |
| **5. Task Planning & Parallel Tracks** | [`driangle/taskmd`](https://github.com/driangle/taskmd) (one Markdown file per task in `tasks/` with `dependencies`, `touches`, and `verify:`) |
| **6. Agent-Agnostic Core & CI** | Canonical `AGENTS.md` + `.agents/skills/` + `.githooks/pre-push` + `.github/workflows/ci.yml`, with thin adapters for **`agy`**, **`claude`**, and **`codex`** |
| **7. Agent GitHub Layer** | `just` recipes that take a task from pick-up to a ready PR. You merge it, or an assistant on the host in [Captain mode](#buddy-and-captain-mode), but never an agent in the container. Only these recipes read the agents' GitHub token (see below, [ADR-0012](./docs/adr/0012-agent-published-draft-prs.md)) |

**The agent GitHub layer in detail**

| Part | What it does |
| :--- | :--- |
| `scripts/agent-github.sh` | Shared library for the scripts below: token, `gh` calls, fetch, push, and the check of `main`'s rules |
| `scripts/agent-flow.sh` | `just sync-main`, `just pick`, `just start-task`, `just cleanup-merged` |
| `scripts/agent-pr.sh` | `just publish`, `just pr-status`, `just close-superseded` |
| `scripts/task-workflow.sh` | `just handoff`, `just verdict`, `just record-verdict`, `just reopen` (task state) |
| `scripts/agent-gate.sh` | Shared by the two above: runs the gate and records the commit it passed on, so that `just publish` needn't repeat it after a review that changed nothing |
| `scripts/setup-github.sh` | `just setup-github`: run by the human on the host; applies the rulesets in `.github/rulesets/` and explains the token, both for the declared `github.tier` and `github.merge_gate` |
| `scripts/captain.sh` | No recipe: an assistant **on the host** runs it with `bash`. It starts and ends a Captain run, reaches the agents in the container, and is the only way a host Captain may approve and merge. See [Buddy and Captain Mode](#buddy-and-captain-mode) |
| `scripts/agent-config.sh` | Reads and validates `.agenticwork.json`, the [project settings](#project-settings-agenticworkjson) the recipes use |

* **Token:** it lives only in the main checkout's `.env`. The recipes read it on each run and hand it only to the `gh` and `git` processes they start, so no pane has it in its environment. This is not a hard wall: an agent could read the file, which `AGENTS.md` and the deny rules of Claude Code and `agy` forbid. Codex has rules for commands (`gh`, `git push`) but can't deny file reads, and even with Claude Code's rule a recursive `grep` prints the file's lines.
* **Push allow list:** only `task/*`, `plan/*` and `fix/*` branches, fast-forward only. Never `main`, never a tag, never a force push.
* **Fail-closed rule check:** `just publish` pushes only after GitHub confirms that `main` requires a PR and the approval check and blocks force pushes and deletion. With `github.merge_gate: approval`, `main` must also require an approval from your account. If that cannot be confirmed, nothing is pushed.
* **Exit codes:** 0 success, 1 error, 2 idle (nothing to do, or waiting for you), 3 needs host (run the printed commands yourself).
* **Who merges:** you, or an assistant on the host in [Captain mode](#buddy-and-captain-mode), if the project allows it and you ask for it. **Agents in the container never approve or merge.** How firm that is depends on `github.merge_gate` ([ADR-0013](./docs/adr/0013-agent-agnostic-guards.md), [ADR-0014](./docs/adr/0014-project-configuration.md)):
  * **`human` (default): a rule, not a wall.** The Tier 2 token belongs to your own account, so it could merge a PR whose checks pass.
  * **`approval`: a wall.** The token belongs to a separate machine user, and GitHub refuses to merge an agent's PR until its last push is approved from your account.

See [docs/adr/](./docs/adr/README.md) (`ADR-0001` … `ADR-0016`) for the full design rationale and security boundaries.

> **New here?** Open [explainer/index.html](./explainer/index.html) in a browser for an interactive, self-contained tour: every part and how they connect, how to create a project, the Worker ↔ Reviewer workflow as an animation, and how to maintain and upgrade it. It needs no server or internet connection, and can be deleted from projects created from the template.

---

## Quick Start

### 1. Build the Shared Base Image (Once)

On Windows (PowerShell):
```powershell
.\scripts\build-base-image.ps1
```

On WSL / Linux / macOS:
```bash
./scripts/build-base-image.sh
```

This builds `agentic-work-base:<version>` (the version in [base-image/VERSION](./base-image/VERSION)) plus `agentic-work-base:latest`, containing pinned + SHA256-verified `just`, `taskmd`, `hadolint`, and `bats`, fixed versions of `claude`, `codex`, `agy`, and `herdr`, commit-pinned `obra/superpowers` skills, `gh`, and `shellcheck` (as the non-root user `dev`, UID/GID 1000, with no runtime `sudo`). The image is labeled `org.opencontainers.image.revision` (the template commit) and `org.opencontainers.image.version`. The build refuses to overwrite an existing version tag: bump `base-image/VERSION` when the Dockerfile changes, or pass `--force` (`-Force` on PowerShell) to rebuild the same version. A rebuild doesn't bring newer agent CLIs; only a changed version in the Dockerfile does.

Each base-image release is tagged in this repository as `base-image/vX.Y.Z` (the `base-image/VERSION` it built, [ADR-0007](./docs/adr/0007-template-project-split-and-init.md)). On a new machine, check out the tag a project pins (`git checkout base-image/v<BASE_IMAGE_TAG>`) and run the build script once before opening that project's DevContainer.

**Releasing a base image (maintainers):** after a PR that raises `base-image/VERSION` is merged and its `Build and verify agentic-work-base` check is green on `main`, run this on the **host** with your own `gh` login (on Windows in Git Bash):
```bash
bash scripts/template/release-base-image.sh --dry-run   # runs every check and prints the plan
bash scripts/template/release-base-image.sh
```
It builds the image from the merge commit that raised the version, in a temporary clone, so your branch and uncommitted changes don't matter. It checks the image's labels, asks you to type the tag name, and only then pushes `base-image/vX.Y.Z`. A pushed tag is permanent, because the ruleset blocks moving or deleting it. If the version already exists locally with other labels, the script stops; `--force` rebuilds it. To build an image without releasing it, use the build script above.

Releases of the template itself are tagged `vX.Y.Z`, a separate namespace from `base-image/vX.Y.Z`: a release names the whole template (recipes, skills, docs, rulesets), and its `BASE_IMAGE_TAG` names the image it expects. Release tags mark tested snapshots of the template; GitHub's `--template` (step 2 below) always copies the current `main`. Both tag namespaces are protected against updates and deletion by template-only rulesets (`just setup-github`). **The PR that prepares a release raises `version=` in [.agentic-template](./.agentic-template)** to the new version: `just init-project` writes it into a new project's README ("Created from AgenticWork_Base `v1.0.0` or later, initialized on …"), because a copied project has neither the template's tags nor its history. "Or later", because `main` can be ahead of the last release.

**Releasing the template (maintainers):**
1. If `base-image/` changed since the last image release, release the image first (see above).
2. Open the release PR, which raises `version=` in `.agentic-template` to the new version.
3. On that branch, after committing: `just release-check 1.1.0`. It fails if the marker has another version, the version isn't higher than every `v*` tag on GitHub, the tag of the current `base-image/VERSION` is missing on GitHub, isn't on `main` or names another `base-image/`, or a task is `in-progress` or `in-review`. It also lists open work for you to judge: tasks tagged `base-image` or `human`, unfinished specs and ADRs, and `FOLLOW-UP:` entries without a `PROMOTED:` line. The list never blocks.
4. Merge the PR and wait until every check on `main` is green.
5. On the **host**, with your own `gh` login (on Windows in Git Bash), run the tag script. It tags the tip of `main` on GitHub, whatever your checkout holds. It repeats the release check on that commit, requires green checks there, asks you to type the tag name, pushes `vX.Y.Z`, and creates a draft GitHub Release with notes since the previous release tag:
   ```bash
   bash scripts/template/release-template.sh --dry-run 1.1.0   # runs every check and prints the plan
   bash scripts/template/release-template.sh 1.1.0
   ```
6. Open the draft that the script links to, edit the notes and publish it. If only the draft failed, the tag stays, and the script prints the command to repeat.

`.devcontainer/Dockerfile` pins `ARG BASE_IMAGE=agentic-work-base` and `ARG BASE_IMAGE_TAG=<version>`; fresh clones build on any day because the tag comes from `base-image/VERSION`, not from the build date.

**Keeping pins current:** Dependabot (`.github/dependabot.yml`) opens weekly PRs for the SHA-pinned GitHub Actions and for the digest-pinned `ubuntu:26.04` base image. The `ARG` pins in `base-image/Dockerfile` (`just`, `taskmd`, `hadolint`, `bats`, `claude`, `codex`, `agy`, `herdr`, `superpowers`) are bumped by hand. The agent CLIs and Herdr don't update on their own either, so **updates, security fixes included, arrive only when someone raises a version**: `just update-cli` shows what is new. Any PR that changes `base-image/` must also bump `base-image/VERSION` and `BASE_IMAGE_TAG` in `.devcontainer/Dockerfile`; CI (`just check-image-version-bump`, `just check-image-pin`) fails otherwise.

### 2. Create a New Project from This Template

1. Create a new repo from this GitHub template:
   ```powershell
   gh repo create my-project --template mLuca/AgenticWork_Base --private --clone
   ```
2. Add your language toolchain (Python, Rust, Go, .NET, etc.) to `.devcontainer/Dockerfile` and keep `ARG BASE_IMAGE_TAG` pinned to the base image version you built (bump it deliberately when you adopt a newer base image).
3. Open the project in your IDE's **Reopen in Container** workflow (or DevContainer CLI).
   * `.devcontainer/post-create.sh` automatically wires global Superpowers skills, Herdr integrations (`antigravity-cli`, `claude`, `codex`), container-safe autonomous defaults (with best-effort `agy` deny rules; those for Claude Code and Codex are root-owned files in the image), and the `.claude/skills -> ../.agents/skills` symlink. **Windows hosts:** creating that symlink on the bind-mounted folder needs **Developer Mode** (Settings → System → For developers), or a clone in the WSL2 filesystem. Without it, post-create still completes but prints a boxed `WARNING` (Claude Code then does not load the repo skills); enable Developer Mode and rebuild, or rerun `bash .devcontainer/post-create.sh`.
   * The base image activates the tracked `.githooks/pre-push` guard through `includeIf` rules in its root-owned `/etc/gitconfig`, for repositories under `/workspaces/` and `/tmp/herdr-review/` **inside the container only** (ADR-0009). Other repositories cloned in the container keep their own hooks, your host `.git/config` is never modified, and host pushes are unaffected. The hook is a soft guardrail (`git push --no-verify` bypasses it). The hard boundary is **credentials**: the container holds no write token by default (provided VS Code's credential forwarding is off, see step 3), and a token that can write belongs in `.env` only when `main` has server-side protection (step 5).

### 3. Authenticate Your Agent CLIs (Once per Project)

Inside the project's container terminal, log into whichever CLIs you plan to use:
```bash
agy      # Google OAuth / Gemini API
claude   # Anthropic OAuth / API key
codex    # OpenAI OAuth / API key
```
Auth state is stored in **per-project** named Docker volumes (`agenticwork-{agy,claude,codex}-state-${devcontainerId}`; the git identity and shell history have their own), so logins survive rebuilds of *this* project without sharing tokens, session history, or mutable hooks across different projects.

**Stop VS Code from forwarding your GitHub credentials (once per host, [ADR-0010](./docs/adr/0010-vscode-credential-forwarding.md)).** While VS Code is attached, Dev Containers installs a git credential helper that answers from your host's GitHub sign-in, which is usually **account-wide**, so an agent's `git push` could authenticate as you. In your VS Code **user** settings (not `devcontainer.json`, which the extension does not read for these) set:
```jsonc
"dev.containers.gitCredentialHelperConfigLocation": "none",
"git.terminalAuthentication": false,      // stops VS Code injecting VSCODE_GIT_ASKPASS_* into terminals
"dev.containers.copyGitConfig": false     // optional
```
`just herdr-start` also strips the forwarding variables from agent panes and refuses to start if a credential still answers, but that is a soft guard: a prompt-injected agent runs as the same user as VS Code and can reach its IPC socket. Whether that socket still answers once the settings above are in place is **not verified yet**, so until it is, the only certain boundary for autonomous runs is **not attaching VS Code**: start the container, then attach with `docker exec -it <container> herdr`.

**Set a git identity for this project (once; it survives rebuilds, [ADR-0011](./docs/adr/0011-persistent-git-identity-volume.md)).** With `copyGitConfig` off, or when you attach with `docker exec`, nothing brings your host identity in, and `just handoff` / `just record-verdict` refuse to run (before touching any task state) until one is set. It lives on the per-project volume mounted at `~/.config/git`, holds only `user.name` and `user.email` (`post-create.sh` strips anything else there on every container creation), and carries no credentials:
```bash
git config --file ~/.config/git/config user.name "Your Name"
git config --file ~/.config/git/config user.email "you@example.com"
```
If VS Code still copies your host `~/.gitconfig`, the first container creation seeds the volume from it automatically.

> **Keep account-wide GitHub logins out of the container.** Do **not** mount a shared `~/.config/gh` volume (an account-wide OAuth token breaks project isolation), and keep full `gh` auth on your host. "No token" only means "no GitHub credentials" if VS Code's credential forwarding is switched off (above) or VS Code is not attached while agents run. A token that can write belongs in `.env` only when `main` has **server-side** protection. GitHub Free **private** repositories cannot enable it (the API returns HTTP 403), so there a write token would let an agent push to `main` directly; `just publish` refuses in that case. All tiers are documented in [.env.example](./.env.example) and [ADR-0005](./docs/adr/0005-github-token-tiers-and-pin-automation.md).

### 4. Run Onboarding Task `001`

Complete [tasks/001-configure-project-toolchain.md](./tasks/001-configure-project-toolchain.md): run `just init-project` to delete the template-only files (template tasks, `tests/`, `template.just`, …; see [ADR-0007](./docs/adr/0007-template-project-split-and-init.md)), replace the fail-loud placeholders in `justfile` (`just check`), enable the `project-checks` job in `.github/workflows/ci.yml`, review the [project settings](#project-settings-agenticworkjson), choose `github.tier` and `github.merge_gate` there, keep `captain.allowed` off unless you want [Captain mode](#buddy-and-captain-mode), and only then run `just setup-github` on the host (step 5), and fill in `AGENTS.md` and `docs/architecture.md`.

*(Inside `AgenticWork_Base` itself the gate is `just check-template`: task files, shellcheck, JSON config, hadolint, the image and CI pins, a drift check that keeps [explainer/index.html](./explainer/index.html) on the current Ubuntu release and `base-image/VERSION`, a docs drift check (`just check-docs-drift`: the ADR index, stale "Proposed" ADRs, and the ADR range and the [settings table](#project-settings-agenticworkjson) in this file), and the bats suite in `tests/`. `just pick` skips task `001` there; `just next-template` / `just tracks-template` show the queue.)*

### 5. Let Agents Publish Their Own PRs (Optional, Once per Project)

By default the container has no GitHub token (**Tier 0**): agents commit locally, and you push, open PRs and merge from the host. With a token that can write (**Tier 2**), agents push their own branches, open draft PRs and watch CI, and all that is left is to review and merge: you do that, or a host Captain ([ADR-0012](./docs/adr/0012-agent-published-draft-prs.md)):

1. **Choose `github.tier` and `github.merge_gate`** in [.agenticwork.json](#project-settings-agenticworkjson), then commit and push, together with the result of `just init-project` or after it. Do this before the next step: `just init-project` keeps the template's file, and `just setup-github` applies whatever it declares.
   * **`github.tier`** is the most the recipes may do, whatever the token allows: `2` (default) publishes, `1` only reads PRs and CI, `0` never uses a token.
   * **`github.merge_gate`** decides what GitHub requires for a merge into `main`:

     | | `human` (default) | `approval` |
     | :--- | :--- | :--- |
     | **Choose it for** | A project with one account, such as a personal prototype | Public or shared projects (recommended) |
     | **GitHub requires** | A PR with green checks | The same, plus an approval of the last push from your account |
     | **Could the agents' token merge?** | Yes, a PR whose checks pass. Only the agents' rules forbid it | Not before the PR is approved from your account |
     | **Can you allow [Captain mode](#buddy-and-captain-mode)?** | No | Yes |
     | **Tier 2 token** | Fine-grained, of your own account | Classic, of a machine user: a second GitHub account that you control and only the agents use |
     | **The token reaches** | This repository | Every repository the machine user can write to, so invite it only to projects run with agents |

     `approval` is meant for Tier 2. On Tiers 0 and 1 you open every PR yourself, and GitHub doesn't let you approve your own.
2. **Protect `main`,** after `just init-project` and the two settings are committed and pushed (before `init-project`, the script would also apply the template's own rulesets, whose checks a new project does not have): on the **host**, with your own `gh` login: `just setup-github --dry-run`, then `just setup-github` (without `just`, for example in Git Bash on Windows: `bash scripts/setup-github.sh`). It protects `main` with the tracked rulesets in `.github/rulesets/`, turns on automatic deletion of merged branches, and prints how to create the token for your tier and gate. Exit 3 means your plan has no rulesets (a private repository on GitHub Free): Tier 2 and `approval` are not possible, so stay on Tier 0 or 1.
3. **Create the token exactly as printed,** expiring in at most 90 days:
   * **Tier 2 with `human`:** a fine-grained token for this repository only, with **Contents** and **Pull requests** read and write, **Actions** read, and no access to **Workflows** and **Administration**.
   * **Tier 2 with `approval`:** give the machine user write access to the repository, never admin, and accept the invitation as that account. Signed in as that account, create a classic token with only the scope `public_repo` (public repository) or `repo` (private). Never `workflow`, `admin:*` or `delete_repo`.
   * **Tier 1:** a fine-grained token for this repository only, with **Contents**, **Pull requests** and **Actions** read. **Tier 0:** no token.
4. Copy [.env.example](./.env.example) to `.env` in the main checkout and set `GH_TOKEN` there. Leave the `--env-file` line in `devcontainer.json` commented out: only the `just` recipes read the token, no agent pane has it in its environment, and changing it needs no rebuild.

**Changing the tier or gate later:** merge the change to `.agenticwork.json`, run `git pull --ff-only` on the host, run `just setup-github` again, and replace the token in `.env` as it prints. After a change to `approval`, `just publish` exits 3 until the new ruleset is active. After a change back to `human`, the script only names the approval ruleset; `just setup-github --yes` deletes it.

---

## Project Settings (`.agenticwork.json`)

The workflow recipes take their settings from `.agenticwork.json` in the repository root ([ADR-0014](./docs/adr/0014-project-configuration.md)). The file and every key are optional: whatever is missing has the default below.

| Key | Values | Default | Used by |
| :--- | :--- | :--- | :--- |
| `version` | `1` | `1` | Format of the file |
| `agents.worker` | `agy`, `claude`, `codex`, `shell` | `claude` | `just herdr-start`, `just herdr-add-worker` |
| `agents.reviewer` | the same | `codex` | `just herdr-start`; a different CLI than the Worker's gives a more independent review |
| `pr.max_open` | 1 to 5 | `2` | `just pick` stops while this many agent PRs are open |
| `pr.ready_on_green` | `true`, `false` | `true` | `just pr-status`; with `false` a green PR stays a draft until you mark it ready, [in Captain mode too](#four-facts-before-you-allow-it) |
| `pr.ci_timeout_minutes` | 1 to 9999 | `50` | `just pr-status`: how long it waits for CI |
| `pr.gate_paths` | list of files and directories | `[]` | `just publish` lists changes to them under **Gate changes**, in addition to the built-in paths (`justfile`, `scripts`, `tests`, `.github`, `.agenticwork.json`, …). Plain paths, no patterns |
| `verify.timeout_seconds` | 1 to 86400 | `600` | `just verify`: limit per command |
| `github.tier` | 0 to 2 | `2` | Every recipe that uses GitHub, as an upper limit on what the token may do: `0` never loads it, `1` only reads (`just pick`, `just pr-status`, `just cleanup-merged`) and leaves every write to you, `2` also publishes |
| `github.merge_gate` | `approval`, `human` | `human` | What a merge needs. With `approval`, `just setup-github` makes GitHub require an approval from your account on `main`, and the recipes push only while that rule is active (`just publish`, `just reopen`, `just cleanup-merged`). With `human`, GitHub would let the agents' token merge a green PR; only the agents' own rules forbid it |
| `captain.allowed` | `true`, `false` | `false` | `scripts/captain.sh` on the host. `true` permits [Captain mode](#buddy-and-captain-mode), in which an assistant on the host may approve and merge for you ([ADR-0015](./docs/adr/0015-host-assistant-modes.md)). It never starts it: you still have to ask. It is an error unless `github.merge_gate` is `approval` |

* **Precedence:** a recipe argument (`just herdr-start agy claude`, `just pr-status <id> 20`, `just verify <id> 30`), then an environment variable (`WORKER_AGENT` and `REVIEWER_AGENT` only), then the file, then the default.
* **A change takes effect once it is merged:** the recipes read the file from `main` as last synced, never from the working tree or a branch, so a branch can't change the rules it is checked against.
* **Mistakes are errors:** an unknown key, a wrong type, a value out of range or `captain.allowed` without the `approval` gate fails `just check` on the branch that adds it. If one reaches `main` anyway, the recipes stop and name the key.
* **A new key needs the scripts that know it:** after a merge that adds one, a task branch or a main checkout from before it stops with `unknown key` and prints a way out, usually `just sync-main` and, on a branch, the command to run with the main checkout's copy of the scripts. `just sync-main` and `just pick` in the main checkout get past it by themselves. If the scripts are up to date, there is no such hint: then the key is a mistake.

---

## Daily Workflow

1. **Design (Human + any agent):** Run the `brainstorm-spec` skill → produces `docs/specs/NNNN-<slug>.md` (+ ADR in `docs/adr/` if structural). **Approve before planning,** in Captain mode as well.
2. **Plan (Captain only):** Run the `plan-tasks` skill → breaks the spec into `tasks/` files with `dependencies`, `touches`, and `verify:`, then inspects `just tracks` (`taskmd tracks`). The Captain is the dispatcher: you, a captain pane, or a host Captain during its run. It alone creates task files and IDs, on a `plan/<slug>` branch published with `just publish`. **Nobody commits to local `main`**, so it can always be fast-forwarded. **Approve (merge the plan PR) before execution.** In [Captain mode](#buddy-and-captain-mode) this gate passes to the host Captain, and another agent reviews its plan.
3. **Autonomous Worker ↔ Reviewer Loop (Herdr):**
   Launch a 3-pane Herdr workspace inside the container (mix any pair of `agy`, `claude`, `codex`):
   ```bash
   just herdr-start                 # the CLIs from .agenticwork.json
   # or name them: just herdr-start agy claude
   # optional, for parallel tasks: just herdr-add-worker [<cli>]
   # then attach:
   herdr
   # close the workspace and stop the persistent server (ends the agents' conversations):
   just herdr-stop
   ```
   `just herdr-start` verifies it is running inside an AgenticWork container (`AGENTIC_WORK_CONTAINER=1`), starts a headless `herdr server` if needed, creates (or refreshes) a container-local clone for the Reviewer at `/tmp/herdr-review/<project>`, labels the panes **`worker`**, **`reviewer`**, and **`monitor`**, and exports `WORKER_PANE_ID`, `REVIEWER_PANE_ID`, `MONITOR_PANE_ID`, `WORKER_REPO_ROOT`, and `REVIEW_CLONE` into every pane. Once attached, tell the `worker` pane *"Run `work-task` on the next task"*.
   * **Worker pane (`worker`)** follows `work-task` + Superpowers (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`). It picks a task with `just pick` (or gets an ID from the Captain), works in the worktree `.worktrees/task-<id>` that `just start-task` creates from a freshly synced `main`, commits the `in-progress` claim, implements test-first, and hands off with **`just handoff <id> <round>`**, which runs the gate, sets `in-review`, logs the round, commits `tasks/` (worklogs included, because the Reviewer only sees committed code) and prints the `[HANDOFF:REVIEW]` envelope.
   * **Reviewer pane (`reviewer`, in `$REVIEW_CLONE`)** follows `review-task` (fresh context: the Worker sends `/clear` before round 1, unless `just handoff` sees that another review is open; Stage 1 spec check → Stage 2 architecture/test/doc check, hard cap of **3 rounds** before escalating to `blocked`). It reviews the handoff commit in its clone. It relies on the gate run of `just handoff`, whose commit the envelope and the worklog name, and repeats the gate only where no independent run would follow (no required CI gate, no token, `github.tier` below 2) or where it has a reason to doubt it. A file that exists only in the Worker's tree therefore shows up in CI, not in the review. It records the verdict with **`WORKER_TREE=<worktree> just verdict <id> <approve|changes|block> <round> "<summary>"`**, which writes task state into the Worker's tree only and never commits there (approve: tag `approved`, status stays `in-review`; changes: back to `in-progress`; block: `blocked`).
   * **The Worker commits every verdict** with **`just record-verdict <id>`**; on approval, **`just record-verdict <id> complete`** sets `status: completed` as the branch's final commit.
   * `just active` shows every local `task/*` branch and the status committed on it.
   * **More Workers (optional):** `just herdr-add-worker [<cli>]` adds a pane `worker-2`, `worker-3`, … to the running workspace, with the same guards as `just herdr-start`. All Workers share the one Reviewer. As soon as there are several, only the Captain runs `just pick` and gives each Worker a task ID.
   * **Fresh context for Workers:** a Worker gets `/clear` before each new task too, but never within one, because review rounds and red CI need what it remembers. The Captain sends it (`herdr-orchestrate`); if your single Worker picks its own tasks, send it yourself once it has reported `[CI:GREEN]`.
   * **Stopping and restarting:** `just herdr-stop` (`scripts/herdr-stop.sh`) closes this project's workspace, then stops the server. That ends the agents' conversations, so don't run it while an agent is in the middle of a task. Code, task state and worklogs stay in the worktrees. The workspace has to be closed because a new Herdr server restores saved workspaces and resumes their agents by itself, without the variables, CLI flags and credential guard of `just herdr-start`. After a restart without `herdr-stop` (a container restart, a crash), run `just herdr-start` before you open `herdr`: it replaces the restored workspace with a fresh one. If you opened it with plain `herdr` first, `just herdr-add-worker` refuses; run `just herdr-stop` and then `just herdr-start` in a terminal outside Herdr. If other projects use the same server, close only this workspace (`herdr workspace close <id>`) instead of running `herdr-stop`.
4. **Publish (Worker):** After approval, the Worker runs **`just publish <id>`** (checks the protection of `main`, runs the gate unless only the task's own state changed since it passed, pushes, opens a draft PR) and **`just pr-status <id>`**, which waits for GitHub CI and marks the PR ready for review once it is green (unless `pr.ready_on_green` is `false`). Red CI, a merge conflict, or changes that you or a host Captain request on the PR go through **`just reopen <id> "<reason>"`**: the PR becomes a draft again and the next review round starts, still within the limit of 3. While a ready PR waits to be merged, the Worker may take the next task; `just pick` stops at `pr.max_open` open agent PRs (2 by default) and skips tasks that touch the same files.
5. **Merge (Human Gate; in Captain mode it passes to the host Captain):** Agents in the container never approve or merge. A host Captain merges with `scripts/captain.sh merge`, except for the PRs that [still wait for you](#four-facts-before-you-allow-it). When you merge yourself: review the PR once it is marked ready, and merge it (with `pr.ready_on_green: false`, the Worker tells you when CI is green, and you mark it ready yourself). Look closely at the files its body lists under **Gate changes**: they decide what the checks on this PR prove. The merge is what lands `completed` on `main`: `main` only ever holds `pending` and `completed` tasks, and nobody sets `completed` there by hand ([ADR-0006](./docs/adr/0006-task-state-and-merge-completion.md)). The `task-approvals` CI job (`just check-task-approvals`) fails any change that sets a task `completed` without the `approved` tag; the only exemption is human-gate tasks that were already tagged `human` before the change (they have no Reviewer).

   With `github.merge_gate: human`, that is all. With **`approval`**, GitHub also requires an approval, and how you merge by hand depends on who pushed:

   | PR | How you merge it |
   | :--- | :--- |
   | **An agent's PR** | Approve it, then merge it. A push after your approval voids it, and you have to approve again |
   | **Your own PR** | You can't approve your own PR. Merge it [through the admin bypass](#admin-bypass). Every required check still applies |
   | **An agent's branch that you pushed,** for example because it changes a file in `.github/workflows/` | [Through the admin bypass](#admin-bypass) as well: your approval doesn't count for your own push |

   <a id="admin-bypass"></a>**Merging through the admin bypass by hand (only you, never an agent):** wait until every required check is green. On the PR page, open **Merge Status** at the top right, tick the checkbox with the red text about bypassing the rules in the sidebar, and merge. That is where it was on 2026-12-30; GitHub may change the page.

   If you can't find it, this command is meant to do the same, on the host with your own `gh` login. It merges at once, without asking:

   ```bash
   gh api -X PUT repos/<owner>/<repo>/pulls/<number>/merge -f sha=<head commit> -f merge_method=merge
   ```

   Agents never run this command, not even on the host with your login. A host Captain uses the bypass only through `captain.sh merge`, and only for a PR from your own account. This exact command hasn't been seen to succeed yet: with it we have only seen GitHub refuse the merge while a check was still running. What has worked is the page, and `captain.sh merge`, which uses `gh pr merge --admin` (2027-01-01).

   Afterwards there is nothing to do on the host. `just cleanup-merged` removes the worktree, the branches and the Reviewer clone's leftovers, and `just pick` starts from a freshly synced `main`. Run `cleanup-merged` only inside the container, because worktrees are registered with container paths. The Captain then promotes `FOLLOW-UP:` worklog entries into new tasks on a `plan/<slug>` branch.

**Without a token, or with `github.tier: 0` (Tier 0),** the loop is the same, but every recipe that needs GitHub prints the exact commands for you to run on the host and exits 3. You push the approved branch, open the PR, and check CI before merging: until then the only gate was the local one the Worker and Reviewer ran. A public repository can still be fetched from the container. In a **private** one `just sync-main` exits 3 as well, so after every merge run `git pull --ff-only` on the host; the agents then use `just pick --offline` and `just start-task --offline <id>`.

---

## Buddy and Captain Mode

You can also work with an assistant **on the host**, outside the container: Claude Code, Codex, `agy` or another CLI. It uses your own `gh` login, in one of two modes ([ADR-0015](./docs/adr/0015-host-assistant-modes.md), [ADR-0016](./docs/adr/0016-scope-of-a-captain-run.md)). The rules are in [AGENTS.md](./AGENTS.md) §3, and the assistant's instructions for Captain mode are in the [captain skill](./.agents/skills/captain/SKILL.md). Agents **in the container** never approve or merge, whatever mode the assistant on the host is in.

| | **Buddy** (default) | **Captain mode** |
| :--- | :--- | :--- |
| **When** | In every session | Only if the project allows it **and** you ask for it in the chat |
| **Works on** | What you ask for | The work that you name: approved specs, tasks or something else. It plans the tasks, gives them to the Workers and reviews the PRs on its own |
| **Approves and merges PRs** | Never. It reviews a PR and gives you a recommendation | Yes, through `scripts/captain.sh merge` |
| **You** | Approve specs and task lists, and merge every PR | Approve specs and ADRs, answer questions, and merge the PRs that still wait for you (fact 4 below) |

**How to choose:** stay with the Buddy if you want to see every change before it reaches `main`. Captain mode is for work whose specs or tasks already answer most questions, if you accept the four facts below. Allowing it starts nothing: every session still begins as a Buddy.

**Two meanings of "Captain":** "Captain" alone is the dispatcher, the role that creates tasks and assigns them. You, a pane in the container or a host Captain can have it, and it includes no right to merge. An assistant in Captain mode is called a "host Captain".

> **State on 2027-01-02:** Captain mode is allowed in this repository, and there have been two runs: Claude Code on Windows with Git Bash, for five small tasks. The Captain merged three of them and its own two plans. The other two changed a protected file, so the human merged them. Other CLIs as Captain and macOS haven't been tried. The automated tests of `scripts/captain.sh` run on Linux, with a simulated GitHub and Docker.

### Four Facts Before You Allow It

1. **GitHub can't tell a Captain from you.** It works with your login and your admin rights. Its approvals and merges appear under your name. Only the text of the review says that a Captain wrote it.
2. **A change can reach `main` without any human having seen it.** Your approved spec or task, the review by another agent, CI and the Captain's own review are all that is left. A mistake that all four miss lands on `main`, and can only be reverted afterwards. This includes changes to most files in `scripts/` and `tests/` and to the `justfile`, which decide what the checks prove.
3. **A run has no time limit unless you name one.** It can go on for days. It ends when the named work is done, when you say stop, or when your time limit is over.
4. **Some PRs still wait for you.** `captain.sh` refuses to merge a PR that
   * changes a **protected file**, for example `AGENTS.md`, `.agenticwork.json`, the CI workflows, the rulesets, `.devcontainer/`, the settings of the agent CLIs, or `captain.sh` itself. One such file is enough, and the whole PR is yours. The full list is `PROTECTED_PATHS` and `AGENT_FILES` in [scripts/captain.sh](./scripts/captain.sh);
   * completes a task with the tag `human`;
   * comes from a fork, or from a branch that isn't `task/*`, `plan/*` or `fix/*`, such as a Dependabot PR.

   **With `pr.ready_on_green: false`, every PR by the agents waits for you as well.** It stays a draft when CI is green. `captain.sh` refuses drafts, and a Captain doesn't mark them ready. So you have to mark each one ready on GitHub before the Captain can merge it. If you don't want that, leave the setting at `true`.

**What holds a Captain back, and how firmly:**

| Who enforces it | What | How firm it is |
| :--- | :--- | :--- |
| **GitHub** | Every change to `main` needs a PR with green required checks. No force push to `main`, and nobody deletes it | It holds for a Captain too, while the rulesets are in place. But your admin login could change the rulesets. The required approval stops the agents' account, **not** a Captain: your login can give it, and can bypass it |
| **Only `scripts/captain.sh`** | It merges only during an active run, only the exact commit that was reviewed, and only if no required check has failed on `main` (a PR that repairs `main` is the exception). Fact 4 applies. A task needs the Reviewer's `approved` tag. Other PRs, and every PR from your account, need the name of a second reviewer | It holds only while the assistant uses the script. With your login it could merge without it. The script also can't check whether the named reviewer really did the review |
| **Only instructions** | The assistant uses the script at all, and starts a run only when you ask. It keeps to the work you named. It leaves new or changed specs and ADRs, accounts, secrets, costs, and what can't be undone, such as release tags, to you. What it writes in a review is true | An assistant can misunderstand or ignore instructions. It also reads text from the container, which can try to mislead it |

### Allow Captain Mode in a Project

1. **Use the merge gate `approval`,** with its ruleset active on GitHub: [Quick Start, step 5](#5-let-agents-publish-their-own-prs-optional-once-per-project). Captain mode doesn't work with `human`.
2. **Set `captain.allowed` to `true`** in `.agenticwork.json`, with a PR that you merge yourself. An assistant may prepare the PR. The setting counts once it is on `main`:
   ```json
   "github": { "tier": 2, "merge_gate": "approval" },
   "captain": { "allowed": true }
   ```
   To forbid it again, merge a PR that sets it to `false`. `captain.sh` then refuses every further merge, also during a run.
3. **Check the host:**
   * `git`, `docker` and `gh` are installed, and Docker is running. `just` and `jq` aren't needed.
   * `gh` is logged in with the account that has admin rights on the repository (`gh auth status` shows the account).
   * The project's dev container is running, with the agents in it (`just herdr-start`).
   * There is a `bash`. **On Windows that is Git Bash.** In PowerShell, the word `bash` can start the bash of WSL instead. WSL has another home folder and writes paths differently (`/mnt/c/…`, not `/c/…`), so the noted place of the clone doesn't fit there. To check it, run `bash -c "uname -s"` in PowerShell, and ask the assistant to run it too: a name that begins with `MINGW` or `MSYS` is Git Bash, `Linux` is WSL. `Linux` is right only if the assistant itself was started inside WSL. Otherwise tell the assistant to use Git Bash by its full path, usually `C:\Program Files\Git\bin\bash.exe`. On our PC, `bash` in PowerShell did start WSL. **We haven't tested a run by an assistant that works through PowerShell.**
   * **macOS hasn't been tested either.** The script is written for the old bash 3.2 that macOS has, and its tests pass under bash 3.2 on Linux. macOS itself, with its BSD tools, remains untested.

### Start, Follow and Stop a Run

You only talk to the assistant. It runs `captain.sh` for you.

1. **Ask for it in the chat with the assistant on the host,** and name the work, for example approved specs or tasks:

   > Be the Captain for spec 0007. Stop after 8 hours.

   > Be the Captain and complete the tasks 012 and 014.

   What you tell it in the chat counts, also later in the run: you can add work or leave a decision to it. Only the red lines stay, such as the PRs of fact 4 and release tags, which you take care of yourself. The time limit is optional. The assistant tells you the full name of the repository on GitHub. Check it, because the assistant knows it from a file that the container can change.
2. **Say where the Captain's clone goes.** A Captain doesn't work in your project folder, because the container can write there. It has its own clone of GitHub's `main`. The first time, the assistant asks you for a folder, suggests `~/.agenticwork/<owner>/<repo>/main` and waits for your answer. You can also name the folder in your request. No container may mount it, and it can't be the project's folder, a folder in it or a folder around it. The assistant creates the clone and notes the place. Later runs use it again, and the assistant tells you which one it is.
   * **If you use more than one Docker, or a remote one,** check the containers yourself. `captain.sh` asks only the Docker that the `docker` command uses at that moment (its context, or `DOCKER_HOST`). It doesn't see the containers of a second Docker on your computer. If a remote Docker is selected, it sees none of your computer's containers. Make sure that no container it can't see mounts the clone, the folder `~/.agenticwork/<owner>/<repo>` with the record of the run, or a folder in or around them.
   * **To change the place,** name the new folder while no run is active. The old clone stays on the disk. The assistant deletes it only if you agree, because it can hold work that was never pushed.
3. **Open the session in the clone.** If the assistant was started in the project folder, it asks you to start a new session in the clone and to ask for Captain mode again there. The reason: a CLI loads settings from the folder it starts in, and the container can change those in the project folder. Nothing enforces this step.
4. **Follow the run:**
   * The assistant reports when the work is done, when the run ends and when it has a question. You can ask it at any time.
   * If a question is open, it goes on with other work. If there is none, it waits. Your silence never counts as a yes.
   * Every PR that it merged has a review on GitHub that begins with "A Captain wrote this review". It names the commit, the other reviewer and the gate changes.
   * `bash <clone>/scripts/captain.sh status` shows the run, its time limit and the open agent PRs. You can run it yourself.
5. **Stop it:** say "stop" in the same chat. The assistant ends the run, reports and is a Buddy again. The agents in the container finish the task they have, up to its PR, and get no new one from it. Those PRs then wait for you.
   * **If the chat is lost,** nobody plans or merges any more, but the run still counts as active. Ask for Captain mode in a new chat and say that it replaces the old run. If you only want to end it, say stop there afterwards.

---

## Trying Another CLI Version

`just update-cli` (`scripts/update-cli.sh`) puts another version of `claude`, `codex`, `agy` or `herdr` into the running container, without a new image. **You decide about updates:** no other recipe or skill calls it.

```bash
just update-cli                  # list the installed, the image's and the latest versions; changes nothing
just update-cli agy              # install the latest version
just update-cli agy 1.6.4        # install this version; an older one is the way back
```

* **How long it lasts:** the change survives a restart of the container. The next rebuild brings back the image's versions, so a rebuild undoes every experiment.
* **If it fails:** the working version stays in place. A new program replaces it only after it has started and reported the expected version; for `claude`, whose installer switches by itself, the recipe checks afterwards and switches back. Downloads of `agy` and `herdr` are compared with the SHA-256 that GitHub publishes.
* **Afterwards:** a running agent keeps its old version until you restart its CLI in the pane. `herdr` can only be changed while no server runs, so run `just herdr-stop` first (it ends the agents' conversations) and `just herdr-start` afterwards. The recipe prints what applies. From base image 0.2.8 on, no CLI updates itself, so the version you chose stays.
* **`unknown` in the list:** the vendor's server can't be reached, or, in the column `IMAGE`, the image is older than 0.2.8 and doesn't list its versions in `/etc/agentic-work/cli-versions`.
* **Adopting a version:** change the image in the template, so that every rebuild and every project gets it: raise the CLI's `ARG` in `base-image/Dockerfile` (for `agy` and `herdr` also both checksums, which GitHub shows next to each release file), raise `base-image/VERSION`, release the image, and raise `BASE_IMAGE_TAG` in the project.

---

## Skills Split: Superpowers vs. Repo Skills

| Location | Skills Included | Purpose |
| :--- | :--- | :--- |
| **Base Image (`/opt/agent-skills/`)** | `using-superpowers`, `brainstorming`, `test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`, `finishing-a-development-branch`, `writing-skills` | Universal engineering discipline from commit-pinned `obra/superpowers` |
| **Project Repo (`.agents/skills/`)** | `brainstorm-spec`, `plan-tasks`, `work-task`, `review-task`, `herdr-orchestrate`, and `captain` (only for an assistant on the host in Captain mode) | Workflow glue replacing Superpowers' planning/subagent/review skills so agents natively speak `docs/`, `driangle/taskmd`, and Herdr |
