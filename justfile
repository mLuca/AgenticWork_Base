set shell := ["bash", "-euo", "pipefail", "-c"]

# Template-only recipes (check-template, init-project, ...); deleted by `just init-project` (ADR-0007).
import? 'template.just'

# Show available recipes
default:
    @just --list

# ==============================================================================
# Deterministic Verification Gate (MUST pass before any task moves to in-review)
# ==============================================================================

# Run the complete project deterministic verification gate
# Fails loudly until Task 001 replaces the placeholder recipes below.
check: validate-tasks fmt-check lint typecheck test
    @echo "==> [just check] All verification checks passed."

# Validate driangle/taskmd task frontmatter (fails loudly if taskmd is missing)
validate-tasks:
    @command -v taskmd >/dev/null 2>&1 || { echo "ERROR: taskmd not found in PATH (run inside devcontainer)." >&2; exit 1; }
    taskmd validate ./tasks

# Lint all tracked shell scripts and Git hooks with shellcheck (discovered via git, so deleting a script never breaks this)
lint-shell:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v shellcheck >/dev/null 2>&1 || { echo "ERROR: shellcheck not found in PATH." >&2; exit 1; }
    listed="$(git ls-files '*.sh' .githooks/)"   # fails loudly outside a usable git checkout
    mapfile -t files < <(while IFS= read -r f; do [ -f "${f}" ] && printf '%s\n' "${f}"; done <<<"${listed}")
    [ "${#files[@]}" -gt 0 ] || { echo "ERROR: no shell scripts found to lint." >&2; exit 1; }
    printf '    %s\n' "${files[@]}"
    shellcheck "${files[@]}"

# Validate tracked JSON/JSONC files (comments and trailing commas allowed) with a zero-dependency Node script
validate-json:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v node >/dev/null 2>&1 || { echo "ERROR: node not found in PATH." >&2; exit 1; }
    listed="$(git ls-files '*.json' '*.jsonc')"   # fails loudly outside a usable git checkout
    mapfile -t files < <(while IFS= read -r f; do [ -f "${f}" ] && printf '%s\n' "${f}"; done <<<"${listed}")
    [ "${#files[@]}" -gt 0 ] || { echo "No JSON files to validate."; exit 0; }
    printf '    %s\n' "${files[@]}"
    node scripts/validate-jsonc.js "${files[@]}"

# TODO (Task 001): Replace placeholders below with your project's real checks.
# These intentionally fail loudly so `just check` can never report a false green.
fmt-check:
    @echo "ERROR: fmt-check is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

lint:
    @echo "ERROR: lint is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

typecheck:
    @echo "ERROR: typecheck is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

test:
    @echo "ERROR: test is not configured yet. Complete tasks/001-configure-project-toolchain.md first." >&2
    @exit 1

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

# Launch a Herdr Worker + Reviewer + Monitor workspace (container-only)
# Example: just herdr-start claude codex
#          just herdr-start agy claude
herdr-start worker="claude" reviewer="codex":
    WORKER_AGENT={{quote(worker)}} REVIEWER_AGENT={{quote(reviewer)}} bash ./scripts/herdr-start.sh

# Stop the persistent headless Herdr server
herdr-stop:
    herdr server stop

# Inspect Herdr panes and integration status
herdr-status:
    herdr integration status
    herdr pane list
