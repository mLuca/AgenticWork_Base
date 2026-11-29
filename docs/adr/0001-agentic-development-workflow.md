# ADR-0001: Agent-Agnostic DevContainer Workflow with Herdr, Superpowers, and `taskmd`

* **Status:** Accepted (partially superseded by ADR-0003 and ADR-0004)
* **Date:** 2026-11-29

---

## Context

We want a repeatable, safe, and professional multi-agent software development workflow across projects that:
1. Protects the host machine and prevents agents on different projects from interfering with each other.
2. Enforces disciplined engineering practices (design-before-code, TDD, root-cause debugging, verification).
3. Enables autonomous Worker ↔ Reviewer iteration without constant human babysitting.
4. Persists agreed architectural/design decisions and task state cleanly in Git without SaaS OAuth friction.
5. Remains agent-agnostic while working seamlessly with `agy`, `claude`, and `codex`.

## Decision

1. **Isolation via layered DevContainers:**
   * A shared base image (`base-image/Dockerfile`) bundles `herdr`, `taskmd`, `just`, `agy`, `claude`, `codex`, and curated `obra/superpowers` skills.
   * Each project layers only its language toolchain in `.devcontainer/Dockerfile`.
   * Persistent named Docker volumes preserve CLI login state (`~/.gemini`, `~/.claude`, `~/.codex`) without exposing host filesystems or other project workspaces.
   * Inner OS-level CLI sandboxes (`agy`, `codex`) are disabled inside the container because the container itself is the sandbox boundary.

2. **Agent-agnostic repo conventions + thin adapters:**
   * `AGENTS.md` and `.agents/skills/*/SKILL.md` are the canonical sources of truth (read natively by `agy` and `codex`).
   * Claude Code is wired via `CLAUDE.md` (`@AGENTS.md`) and a Linux-only `.claude/skills -> ../.agents/skills` symlink created by `post-create.sh` (gitignored so Windows clones never suffer broken POSIX symlinks).

3. **Curated two-tier skills architecture:**
   * Nine engineering-craft skills from `obra/superpowers` are installed globally in `/opt/agent-skills/`.
   * Five overlapping Superpowers planning/subagent/review skills are excluded and replaced by repo skills in `.agents/skills/` (`brainstorm-spec`, `plan-tasks`, `work-task`, `review-task`, `herdr-orchestrate`) that speak `docs/`, `driangle/taskmd`, and Herdr natively.

4. **Git-native memory and work tracking:**
   * Design memory lives in `docs/architecture.md` (living truth), `docs/adr/` (append-only rationale), and `docs/specs/` (per-feature specs).
   * Tasks live as individual YAML-frontmatter Markdown files in `tasks/` managed by `driangle/taskmd` (using `dependencies` and `touches` for conflict-free `taskmd tracks`).

5. **Guarded autonomous execution:**
   * Deterministic `just check` must pass before any Reviewer wake-up.
   * Worker ↔ Reviewer loops communicate via Herdr panes with a strict 3-round circuit breaker that escalates deadlocks to `blocked` for human intervention.
   * Humans gate upstream approval (Specs + Task plans) and downstream merge to `main`.

## Alternatives Considered

1. **Installing full `obra/superpowers` unmodified alongside `taskmd` and Herdr:** Rejected because Superpowers' built-in `writing-plans`, `subagent-driven-development`, and `requesting-code-review` conflict directly with `taskmd` files and Herdr pane orchestration.
2. **Single monolithic `TASKS.md` file:** Rejected because parallel Worker agents in git worktrees cause frequent merge conflicts on a single shared task file.
3. **External SaaS issue trackers (Jira/Linear/GitHub Issues):** Rejected to avoid credential sprawl inside containers and keep task history diffable alongside code in Git.

## Consequences

* **Positive:** High autonomy inside a reproducible sandbox; seamless cross-model Worker/Reviewer pairing (`agy`, `claude`, `codex`); durable project memory across agent sessions.
* **Negative / Tradeoffs:** Requires building/refreshing the shared `agentic-work-base:latest` image periodically and maintaining the 5 thin workflow skills when `taskmd` or Herdr CLIs evolve.
