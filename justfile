set shell := ["bash", "-euo", "pipefail", "-c"]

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

# Run checks on the template infrastructure itself (used by AgenticWork_Base)
check-template: validate-tasks lint-shell validate-json check-image-pin
    @echo "==> [just check-template] All template checks passed."

# Ensure .devcontainer/Dockerfile pins the same base image version that base-image/VERSION builds
check-image-pin:
    #!/usr/bin/env bash
    set -euo pipefail
    built="$(tr -d '[:space:]' < base-image/VERSION)"
    pinned="$(sed -n 's/^ARG BASE_IMAGE_TAG=//p' .devcontainer/Dockerfile | head -n 1)"
    if [ "${built}" != "${pinned}" ]; then
        echo "ERROR: .devcontainer/Dockerfile pins BASE_IMAGE_TAG='${pinned}' but base-image/VERSION is '${built}'." >&2
        exit 1
    fi

# Fail if anything under base-image/ (other than VERSION) changed since <base> without a VERSION bump.
# CI passes the PR's base tip; locally the default compares against the merge-base with origin/main.
check-image-version-bump base="origin/main":
    #!/usr/bin/env bash
    set -euo pipefail
    ref="$(git merge-base "{{base}}" HEAD 2>/dev/null || echo "{{base}}")"
    changed="$(git diff --name-only "${ref}" HEAD -- base-image)"
    image_files="$(grep -vx 'base-image/VERSION' <<<"${changed}" || true)"
    if [ -n "${image_files}" ] && ! grep -qx 'base-image/VERSION' <<<"${changed}"; then
        echo "ERROR: base-image/ changed without a base-image/VERSION bump:" >&2
        echo "${image_files}" | sed 's/^/  /' >&2
        echo "Bump base-image/VERSION and BASE_IMAGE_TAG in .devcontainer/Dockerfile (see ADR-0004)." >&2
        exit 1
    fi

# Validate driangle/taskmd task frontmatter (fails loudly if taskmd is missing)
validate-tasks:
    @command -v taskmd >/dev/null 2>&1 || { echo "ERROR: taskmd not found in PATH (run inside devcontainer)." >&2; exit 1; }
    taskmd validate ./tasks

# Lint all shell scripts and Git hooks with shellcheck
lint-shell:
    @command -v shellcheck >/dev/null 2>&1 || { echo "ERROR: shellcheck not found in PATH." >&2; exit 1; }
    shellcheck \
        base-image/agent-container-init.sh \
        .devcontainer/post-create.sh \
        scripts/build-base-image.sh \
        scripts/herdr-start.sh \
        .githooks/pre-push

# Validate JSON/JSONC configuration files
validate-json:
    @command -v jq >/dev/null 2>&1 || { echo "ERROR: jq not found in PATH." >&2; exit 1; }
    jq empty .claude/settings.json
    grep -Ev '^\s*//' .devcontainer/devcontainer.json | jq empty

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
    WORKER_AGENT={{worker}} REVIEWER_AGENT={{reviewer}} bash ./scripts/herdr-start.sh

# Stop the persistent headless Herdr server
herdr-stop:
    herdr server stop

# Inspect Herdr panes and integration status
herdr-status:
    herdr integration status
    herdr pane list
