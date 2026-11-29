# AgenticWork Base

A reusable, agent-agnostic project template and DevContainer base for structured, multi-agent software development.

## Architecture at a Glance

| Pillar | Implementation |
| :--- | :--- |
| **1. Isolation** | Layered DevContainer (`base-image/Dockerfile` → `.devcontainer/Dockerfile`) with persistent auth volumes and zero host-filesystem leakage |
| **2. Engineering Discipline** | Curated `obra/superpowers` craft skills installed globally in the base image (TDD, debugging, verification, brainstorming, worktrees) |
| **3. Multi-Agent Orchestration** | [Herdr](https://herdr.dev) hosting independent Worker & Reviewer panes with a 3-round circuit breaker |
| **4. Durable Design Memory** | Git-tracked `docs/architecture.md`, append-only `docs/adr/`, and feature `docs/specs/` |
| **5. Task Planning & Parallel Tracks** | [`driangle/taskmd`](https://github.com/driangle/taskmd) (one Markdown file per task in `tasks/` with `dependencies` & `touches`) |
| **6. Agent-Agnostic Core** | Canonical `AGENTS.md` + `.agents/skills/`, with thin adapters for **`agy`**, **`claude`**, and **`codex`** |

See [docs/adr/0001-agentic-development-workflow.md](./docs/adr/0001-agentic-development-workflow.md) for the full design rationale.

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

This builds `agentic-work-base:latest` containing `gh`, `herdr`, `taskmd`, `just`, `agy`, `claude`, `codex`, and the curated `obra/superpowers` skills. Rebuild it whenever you want to refresh upstream tools or skills.

### 2. Create a New Project from This Template

1. Create a new repo from this GitHub template:
   ```powershell
   gh repo create my-project --template mLuca/AgenticWork_Base --private --clone
   ```
2. Add your language toolchain (Python, Rust, Go, .NET, etc.) to `.devcontainer/Dockerfile`.
3. Open the project in your IDE's **Reopen in Container** workflow (or DevContainer CLI).
   * `.devcontainer/post-create.sh` automatically wires global Superpowers skills, Herdr integrations (`antigravity-cli`, `claude`, `codex`), container-safe autonomous defaults, and the `.claude/skills -> ../.agents/skills` symlink.

### 3. Authenticate Your Agent CLIs (Once)

Inside the container terminal, log into whichever CLIs you plan to use:
```bash
agy      # Google OAuth / Gemini API
claude   # Anthropic OAuth / API key
codex    # OpenAI OAuth / API key
```
Auth state is persisted in named Docker volumes (`agenticwork-{agy,claude,codex}-state`), so logins survive container rebuilds and are shared across projects without exposing project codebases to each other.

> **GitHub auth isolation (`gh`):** Do **not** mount a shared `~/.config/gh` volume across containers (an account-wide OAuth token breaks project isolation). Keep full `gh` auth on your host, and if you want agents in a specific project to open draft PRs or inspect CI checks, pass a single-repo **Fine-Grained PAT** via `.env` (see [.env.example](./.env.example)).

### 4. Run Onboarding Task `001`

Complete [tasks/001-configure-project-toolchain.md](./tasks/001-configure-project-toolchain.md) to wire your real formatter, linter, typechecker, and test suite into `justfile` (`just check`) and fill in `AGENTS.md` and `docs/architecture.md`.

---

## Daily Workflow

1. **Design (Human + any agent):** Run the `brainstorm-spec` skill → produces `docs/specs/NNNN-<slug>.md` (+ ADR in `docs/adr/` if structural). **Approve before planning.**
2. **Plan (Human + any agent):** Run the `plan-tasks` skill → breaks the spec into `tasks/` files with `dependencies` and `touches`, then inspects `just tracks` (`taskmd tracks`). **Approve before execution.**
3. **Autonomous Worker ↔ Reviewer Loop (Herdr):**
   Launch a 3-pane Herdr workspace inside the container (mix any pair of `agy`, `claude`, `codex`):
   ```bash
   just herdr-start claude codex
   # or: just herdr-start agy claude
   # then attach:
   herdr
   ```
   `just herdr-start` automatically starts a headless `herdr server` if needed, labels the panes **`worker`**, **`reviewer`**, and **`monitor`**, and exports `WORKER_PANE_ID`, `REVIEWER_PANE_ID`, and `MONITOR_PANE_ID` into every pane. Once attached, just tell the `worker` pane *"Run `work-task` on the next task"* — no manual pane-ID copy/paste needed.
   * **Worker pane (`worker`)** follows `work-task` + Superpowers (`test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`) and must pass `just check` before handing off.
   * **Reviewer pane (`reviewer`)** follows `review-task` (fresh context, Stage 1 spec check → Stage 2 architecture/test/doc check, hard cap of **3 rounds** before escalating to `blocked`).
4. **Merge (Human):** Review the clean approved branch/PR and merge to `main` (recommended: push/merge from the host or via a repo-scoped token with branch protection on `main`).

---

## Skills Split: Superpowers vs. Repo Skills

| Location | Skills Included | Purpose |
| :--- | :--- | :--- |
| **Base Image (`/opt/agent-skills/`)** | `using-superpowers`, `brainstorming`, `test-driven-development`, `systematic-debugging`, `verification-before-completion`, `receiving-code-review`, `using-git-worktrees`, `finishing-a-development-branch`, `writing-skills` | Universal engineering discipline from upstream `obra/superpowers` |
| **Project Repo (`.agents/skills/`)** | `brainstorm-spec`, `plan-tasks`, `work-task`, `review-task`, `herdr-orchestrate` | Workflow glue replacing Superpowers' planning/subagent/review skills so agents natively speak `docs/`, `driangle/taskmd`, and Herdr |
