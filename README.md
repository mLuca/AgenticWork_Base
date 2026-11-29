# AgenticWork Base

A reusable, agent-agnostic project template and DevContainer base for structured, multi-agent software development.

## Architecture at a Glance

| Pillar | Implementation |
| :--- | :--- |
| **1. Isolation** | Layered DevContainer (`base-image/Dockerfile` → `.devcontainer/Dockerfile`) with **per-project** CLI state volumes, no runtime `sudo`, and zero host-filesystem leakage |
| **2. Engineering Discipline** | Commit-pinned, curated `obra/superpowers` craft skills installed globally in the base image (TDD, debugging, verification, brainstorming, worktrees) |
| **3. Multi-Agent Orchestration** | [Herdr](https://herdr.dev) hosting independent Worker & Reviewer panes (with a dedicated Reviewer git worktree and a 3-round circuit breaker) |
| **4. Durable Design Memory** | Git-tracked `docs/architecture.md`, append-only `docs/adr/`, and feature `docs/specs/` |
| **5. Task Planning & Parallel Tracks** | [`driangle/taskmd`](https://github.com/driangle/taskmd) (one Markdown file per task in `tasks/` with `dependencies`, `touches`, and `verify:`) |
| **6. Agent-Agnostic Core & CI** | Canonical `AGENTS.md` + `.agents/skills/` + `.githooks/pre-push` + `.github/workflows/ci.yml`, with thin adapters for **`agy`**, **`claude`**, and **`codex`** |

See [docs/adr/](./docs/adr/README.md) (`ADR-0001`, `ADR-0002`, `ADR-0003`) for the full design rationale and security boundaries.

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

This builds both a versioned tag (`agentic-work-base:YYYY.MM.DD`) and `agentic-work-base:latest` containing pinned + SHA256-verified `just` and `taskmd`, pinned `@openai/codex`, commit-pinned `obra/superpowers` skills, `gh`, `shellcheck`, `herdr`, `agy`, and `claude` (with no runtime `sudo`). Pin `ARG BASE_IMAGE=agentic-work-base:YYYY.MM.DD` in each project's `.devcontainer/Dockerfile` for reproducible rebuilds.

### 2. Create a New Project from This Template

1. Create a new repo from this GitHub template:
   ```powershell
   gh repo create my-project --template mLuca/AgenticWork_Base --private --clone
   ```
2. Add your language toolchain (Python, Rust, Go, .NET, etc.) to `.devcontainer/Dockerfile` and pin `BASE_IMAGE` to your current versioned tag.
3. Open the project in your IDE's **Reopen in Container** workflow (or DevContainer CLI).
   * `.devcontainer/post-create.sh` automatically wires global Superpowers skills, Herdr integrations (`antigravity-cli`, `claude`, `codex`), container-safe autonomous defaults (with `agy` deny rules), `.githooks/pre-push` via `core.hooksPath`, and the `.claude/skills -> ../.agents/skills` symlink.

### 3. Authenticate Your Agent CLIs (Once per Project)

Inside the project's container terminal, log into whichever CLIs you plan to use:
```bash
agy      # Google OAuth / Gemini API
claude   # Anthropic OAuth / API key
codex    # OpenAI OAuth / API key
```
Auth state is stored in **per-project** named Docker volumes (`agenticwork-{agy,claude,codex}-state-${devcontainerId}`), so logins survive rebuilds of *this* project without sharing tokens, session history, or mutable hooks across different projects.

> **GitHub auth isolation (`gh`):** Do **not** mount a shared `~/.config/gh` volume across containers (an account-wide OAuth token breaks project isolation). Keep full `gh` auth on your host, and if you want agents in a specific project to open draft PRs or inspect CI checks, pass a single-repo **Fine-Grained PAT** via `.env` (see [.env.example](./.env.example)) alongside GitHub branch protection on `main`.

### 4. Run Onboarding Task `001`

Complete [tasks/001-configure-project-toolchain.md](./tasks/001-configure-project-toolchain.md) to replace the fail-loud placeholders in `justfile` (`just check`), enable the `project-checks` job in `.github/workflows/ci.yml`, and fill in `AGENTS.md` and `docs/architecture.md`.

*(To validate the template infrastructure itself inside `AgenticWork_Base`, run `just check-template`.)*

---

## Daily Workflow

1. **Design (Human + any agent):** Run the `brainstorm-spec` skill → produces `docs/specs/NNNN-<slug>.md` (+ ADR in `docs/adr/` if structural). **Approve before planning.**
2. **Plan (Human + any agent):** Run the `plan-tasks` skill → breaks the spec into `tasks/` files with `dependencies`, `touches`, and `verify:`, then inspects `just tracks` (`taskmd tracks`). **Approve before execution.**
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
   `just herdr-start` verifies it is running inside an AgenticWork container (`AGENTIC_WORK_CONTAINER=1`), creates an isolated detached git worktree at `.worktrees/reviewer` for the Reviewer, starts a headless `herdr server` if needed, labels the panes **`worker`**, **`reviewer`**, and **`monitor`**, and exports `WORKER_PANE_ID`, `REVIEWER_PANE_ID`, and `MONITOR_PANE_ID` into every pane. Once attached, tell the `worker` pane *"Run `work-task` on the next task"*.
   * **Worker pane (`worker`)** follows `work-task` + Superpowers (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`) and must pass `just check` before handing off.
   * **Reviewer pane (`reviewer`, in `.worktrees/reviewer`)** follows `review-task` (fresh context, Stage 1 spec check → Stage 2 architecture/test/doc check, hard cap of **3 rounds** before escalating to `blocked`). On approval, it keeps status `in-review` and tags the task `approved`.
4. **Merge (Human Gate):** Review the approved branch/PR, verify CI is green, merge to `main`, and mark the task `completed` (`taskmd set <id> --status completed`).

---

## Skills Split: Superpowers vs. Repo Skills

| Location | Skills Included | Purpose |
| :--- | :--- | :--- |
| **Base Image (`/opt/agent-skills/`)** | `using-superpowers`, `brainstorming`, `test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`, `finishing-a-development-branch`, `writing-skills` | Universal engineering discipline from commit-pinned `obra/superpowers` |
| **Project Repo (`.agents/skills/`)** | `brainstorm-spec`, `plan-tasks`, `work-task`, `review-task`, `herdr-orchestrate` | Workflow glue replacing Superpowers' planning/subagent/review skills so agents natively speak `docs/`, `driangle/taskmd`, and Herdr |
