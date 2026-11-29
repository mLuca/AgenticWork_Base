set shell := ["bash", "-euo", "pipefail", "-c"]

# Show available recipes
default:
    @just --list

# ==============================================================================
# Deterministic Verification Gate (MUST pass before any task moves to in-review)
# ==============================================================================

# Run the complete deterministic verification gate
check: validate-tasks fmt-check lint typecheck test
    @echo "==> [just check] All verification checks passed."

# Validate driangle/taskmd task frontmatter
validate-tasks:
    @if command -v taskmd >/dev/null 2>&1; then \
        taskmd validate ./tasks; \
    else \
        echo "NOTE: taskmd not installed in this shell (run inside devcontainer)."; \
    fi

# TODO (Task 001): Replace placeholders below with your project's real checks
fmt-check:
    @echo "[placeholder] fmt-check: wire your formatter check (e.g., ruff format --check, prettier --check, cargo fmt --check)"

lint:
    @echo "[placeholder] lint: wire your linter (e.g., ruff check, eslint, cargo clippy)"

typecheck:
    @echo "[placeholder] typecheck: wire your type checker (e.g., mypy/pyright, tsc --noEmit, cargo check)"

test:
    @echo "[placeholder] test: wire your unit test suite (e.g., pytest, vitest run, cargo test, go test ./...)"

# ==============================================================================
# taskmd Convenience Recipes
# ==============================================================================

# List all tasks
tasks:
    taskmd list

# Recommend the next unblocked pending task
next:
    taskmd next

# Show conflict-free parallel execution tracks
tracks:
    taskmd tracks

# Render ASCII dependency graph
graph:
    taskmd graph --format ascii

# Launch taskmd local Kanban web dashboard on port 8080
board:
    taskmd web start

# ==============================================================================
# Herdr Multi-Agent Workspace Helpers
# ==============================================================================

# Launch a Herdr Worker + Reviewer + Shell workspace
# Example: just herdr-start claude codex
#          just herdr-start agy claude
herdr-start worker="claude" reviewer="codex":
    WORKER_AGENT={{worker}} REVIEWER_AGENT={{reviewer}} bash ./scripts/herdr-start.sh

# Inspect Herdr panes and integration status
herdr-status:
    herdr integration status
    herdr pane list
