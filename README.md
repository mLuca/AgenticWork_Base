# AgenticWork Base

A reusable, agent-agnostic project template and DevContainer base for structured, multi-agent software development.

## Architecture at a Glance

| Pillar | Implementation |
| :--- | :--- |
| **1. Isolation** | Layered DevContainer (`base-image/Dockerfile` → `.devcontainer/Dockerfile`) with **per-project** CLI state volumes and no runtime `sudo`. It keeps agents away from the host filesystem outside the project and from other projects' code and credentials. It does **not** block outbound network egress (an agent can exfiltrate this project's code and its per-project tokens), and it does **not** stop a hijacked agent from tampering with the bind-mounted `.git/config` or `.git/hooks/`, which then execute on the **host** the next time you run `git` there. See [ADR-0008](./docs/adr/0008-outbound-network-egress-and-mitigations.md) for the mitigations and the [incident runbook](./docs/adr/0008-outbound-network-egress-and-mitigations.md#decision) (Decision 3) |
| **2. Engineering Discipline** | Commit-pinned, curated `obra/superpowers` craft skills installed globally in the base image (TDD, debugging, verification, brainstorming, worktrees) |
| **3. Multi-Agent Orchestration** | [Herdr](https://herdr.dev) hosting independent Worker & Reviewer panes (the Reviewer works in an isolated container-local clone; a 3-round circuit breaker bounds the loop) |
| **4. Durable Design Memory** | Git-tracked `docs/architecture.md`, append-only `docs/adr/`, and feature `docs/specs/` |
| **5. Task Planning & Parallel Tracks** | [`driangle/taskmd`](https://github.com/driangle/taskmd) (one Markdown file per task in `tasks/` with `dependencies`, `touches`, and `verify:`) |
| **6. Agent-Agnostic Core & CI** | Canonical `AGENTS.md` + `.agents/skills/` + `.githooks/pre-push` + `.github/workflows/ci.yml`, with thin adapters for **`agy`**, **`claude`**, and **`codex`** |

See [docs/adr/](./docs/adr/README.md) (`ADR-0001` … `ADR-0011`) for the full design rationale and security boundaries.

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

This builds `agentic-work-base:<version>` (the version in [base-image/VERSION](./base-image/VERSION)) plus `agentic-work-base:latest`, containing pinned + SHA256-verified `just`, `taskmd`, `hadolint`, and `bats`, pinned `@openai/codex`, commit-pinned `obra/superpowers` skills, `gh`, `shellcheck`, `herdr`, `agy`, and `claude` (as the non-root user `dev`, UID/GID 1000, with no runtime `sudo`). The image is labeled `org.opencontainers.image.revision` (the template commit) and `org.opencontainers.image.version`. The build refuses to overwrite an existing version tag: bump `base-image/VERSION` when the Dockerfile changes, or pass `--force` (`-Force` on PowerShell) to rebuild the same version, for example to pick up newer vendor installers.

Each base-image release is tagged in this repository as `base-image/vX.Y.Z` (the `base-image/VERSION` it built, [ADR-0007](./docs/adr/0007-template-project-split-and-init.md)). On a new machine, check out the tag a project pins (`git checkout base-image/v<BASE_IMAGE_TAG>`) and run the build script once before opening that project's DevContainer.

`.devcontainer/Dockerfile` pins `ARG BASE_IMAGE=agentic-work-base` and `ARG BASE_IMAGE_TAG=<version>`; fresh clones build on any day because the tag comes from `base-image/VERSION`, not from the build date.

**Keeping pins current:** Dependabot (`.github/dependabot.yml`) opens weekly PRs for the SHA-pinned GitHub Actions and for the digest-pinned `ubuntu:26.04` base image. The `ARG` pins in `base-image/Dockerfile` (`just`, `taskmd`, `hadolint`, `bats`, `codex`, `superpowers`) are bumped by hand. Any PR that changes `base-image/` must also bump `base-image/VERSION` and `BASE_IMAGE_TAG` in `.devcontainer/Dockerfile`; CI (`just check-image-version-bump`, `just check-image-pin`) fails otherwise.

### 2. Create a New Project from This Template

1. Create a new repo from this GitHub template:
   ```powershell
   gh repo create my-project --template mLuca/AgenticWork_Base --private --clone
   ```
2. Add your language toolchain (Python, Rust, Go, .NET, etc.) to `.devcontainer/Dockerfile` and keep `ARG BASE_IMAGE_TAG` pinned to the base image version you built (bump it deliberately when you adopt a newer base image).
3. Open the project in your IDE's **Reopen in Container** workflow (or DevContainer CLI).
   * `.devcontainer/post-create.sh` automatically wires global Superpowers skills, Herdr integrations (`antigravity-cli`, `claude`, `codex`), container-safe autonomous defaults (with best-effort `agy` deny rules), and the `.claude/skills -> ../.agents/skills` symlink. **Windows hosts:** creating that symlink on the bind-mounted folder needs **Developer Mode** (Settings → System → For developers), or a clone in the WSL2 filesystem. Without it, post-create still completes but prints a boxed `WARNING` (Claude Code then does not load the repo skills); enable Developer Mode and rebuild, or rerun `bash .devcontainer/post-create.sh`.
   * The base image activates the tracked `.githooks/pre-push` guard through `includeIf` rules in its root-owned `/etc/gitconfig`, for repositories under `/workspaces/` and `/tmp/herdr-review/` **inside the container only** (ADR-0009). Other repositories cloned in the container keep their own hooks, your host `.git/config` is never modified, and host pushes are unaffected. The hook is a soft guardrail (`git push --no-verify` bypasses it). The hard boundary is **credentials**: the container holds no write token by default (provided VS Code's credential forwarding is off, see step 3), and `Contents: write` tokens belong in it only when `main` has server-side protection (see the `gh` note below).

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

> **GitHub auth isolation (`gh`):** Do **not** mount a shared `~/.config/gh` volume across containers (an account-wide OAuth token breaks project isolation). Keep full `gh` auth on your host. By default the container gets **no `GH_TOKEN`**, but that only means "no GitHub credentials" if VS Code's credential forwarding is switched off (above) or VS Code is not attached while agents run. Without that, an attached VS Code hands agents your account-wide sign-in. In Tier 0 you push, open PRs, and merge from the host. For CI inspection, pass a single-repo, **read-only** Fine-Grained PAT via `.env`; only add `Contents: write` and `Pull requests: write` (so agents can open draft PRs) when `main` has **server-side** protection. GitHub Free **private** repositories cannot enable branch protection or rulesets (the API returns HTTP 403), so there a write token would let an agent push to `main` directly (`git push --no-verify` skips the local hook). The three tiers are documented in [.env.example](./.env.example) and [ADR-0005](./docs/adr/0005-github-token-tiers-and-pin-automation.md).

### 4. Run Onboarding Task `001`

Complete [tasks/001-configure-project-toolchain.md](./tasks/001-configure-project-toolchain.md): run `just init-project` to delete the template-only files (template tasks, `tests/`, `template.just`, …; see [ADR-0007](./docs/adr/0007-template-project-split-and-init.md)), replace the fail-loud placeholders in `justfile` (`just check`), enable the `project-checks` job in `.github/workflows/ci.yml`, and fill in `AGENTS.md` and `docs/architecture.md`.

*(Inside `AgenticWork_Base` itself the gate is `just check-template`: task files, shellcheck, JSON config, hadolint, the image and CI pins, a drift check that keeps [explainer/index.html](./explainer/index.html) on the current Ubuntu release and `base-image/VERSION`, and the bats suite in `tests/`. Dispatch there with `just next-template` / `just tracks-template`.)*

---

## Daily Workflow

1. **Design (Human + any agent):** Run the `brainstorm-spec` skill → produces `docs/specs/NNNN-<slug>.md` (+ ADR in `docs/adr/` if structural). **Approve before planning.**
2. **Plan (Captain only):** Run the `plan-tasks` skill → breaks the spec into `tasks/` files with `dependencies`, `touches`, and `verify:`, then inspects `just tracks` (`taskmd tracks`). The Captain alone creates task files and IDs, on a `plan/<slug>` branch merged via PR. **Nobody commits to local `main`**, so the host's `git pull --ff-only` never diverges. **Approve (merge the plan PR) before execution.**
3. **Autonomous Worker ↔ Reviewer Loop (Herdr):**
   Launch a 3-pane Herdr workspace inside the container (mix any pair of `agy`, `claude`, `codex`):
   ```bash
   just herdr-start claude codex
   # or: just herdr-start agy claude
   # then attach:
   herdr
   # stop the persistent server anytime with:
   just herdr-stop
   ```
   `just herdr-start` verifies it is running inside an AgenticWork container (`AGENTIC_WORK_CONTAINER=1`), creates (or refreshes) a container-local clone for the Reviewer at `/tmp/herdr-review/<project>`, starts a headless `herdr server` if needed, labels the panes **`worker`**, **`reviewer`**, and **`monitor`**, and exports `WORKER_PANE_ID`, `REVIEWER_PANE_ID`, `MONITOR_PANE_ID`, `WORKER_REPO_ROOT`, and `REVIEW_CLONE` into every pane. Once attached, tell the `worker` pane *"Run `work-task` on the next task"*.
   * **Worker pane (`worker`)** follows `work-task` + Superpowers (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`). It branches `task/<id>-<slug>` from a fresh `main`, commits the `in-progress` claim, implements test-first, and hands off with **`just handoff <id> <round>`**, which re-runs the gate, sets `in-review`, logs the round, commits `tasks/` (worklogs included, because the Reviewer only sees committed code) and prints the `[HANDOFF:REVIEW]` envelope.
   * **Reviewer pane (`reviewer`, in `$REVIEW_CLONE`)** follows `review-task` (fresh context, Stage 1 spec check → Stage 2 architecture/test/doc check, hard cap of **3 rounds** before escalating to `blocked`). It reviews the handoff commit in its clone and records the verdict with **`WORKER_TREE=<worktree> just verdict <id> <approve|changes|block> <round> "<summary>"`**, which writes task state into the Worker's tree only and never commits there (approve: tag `approved`, status stays `in-review`; changes: back to `in-progress`; block: `blocked`).
   * **The Worker commits every verdict** with **`just record-verdict <id>`**; on approval, **`just record-verdict <id> complete`** sets `status: completed` as the branch's final commit.
   * `just active` shows every local `task/*` branch and the status committed on it.
   * **Tier 0 caveat:** with no container token, the only gate before you push is the local `just check` the Worker and Reviewer ran in the container. GitHub CI runs only once **you** push the branch from the host, so read its result before merging.
4. **Merge (Human Gate):** Push the branch from the host, review the approved PR, verify CI is green, and merge it. The merge is what lands `completed` on `main`: `main` only ever holds `pending` and `completed` tasks, and nobody sets `completed` there by hand ([ADR-0006](./docs/adr/0006-task-state-and-merge-completion.md)). The `task-approvals` CI job (`just check-task-approvals`) fails any change that sets a task `completed` without the `approved` tag; the only exemption is human-gate tasks that were already tagged `human` before the change (they have no Reviewer). If you request changes on the PR, the Worker sets the task back to `in-progress` and removes `approved`. After every merge, run `git pull --ff-only` on the host so the next branch starts from a fresh `main` (required in Tier 0, where the container cannot fetch). The Captain then promotes `FOLLOW-UP:` worklog entries into new tasks on a `plan/<slug>` branch.

---

## Skills Split: Superpowers vs. Repo Skills

| Location | Skills Included | Purpose |
| :--- | :--- | :--- |
| **Base Image (`/opt/agent-skills/`)** | `using-superpowers`, `brainstorming`, `test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`, `finishing-a-development-branch`, `writing-skills` | Universal engineering discipline from commit-pinned `obra/superpowers` |
| **Project Repo (`.agents/skills/`)** | `brainstorm-spec`, `plan-tasks`, `work-task`, `review-task`, `herdr-orchestrate` | Workflow glue replacing Superpowers' planning/subagent/review skills so agents natively speak `docs/`, `driangle/taskmd`, and Herdr |
