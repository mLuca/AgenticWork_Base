#!/usr/bin/env bats
# `just init-project` (ADR-0007): strips template-only paths from a fresh copy of the template.
# Each test copies the current working tree (tracked + untracked, not ignored) into a new repo.

setup() {
    load test_helper
    PROJ="${BATS_TEST_TMPDIR}/my-project"
    mkdir -p "${PROJ}"
    # shellcheck disable=SC2016 # $1 belongs to the inner sh
    (cd "${REPO_ROOT}" && git ls-files -z -co --exclude-standard \
        | xargs -0 -I{} sh -c '[ -e "$1" ] && printf "%s\0" "$1"' _ {}) \
        | (cd "${REPO_ROOT}" && tar --null -T - -cf -) | tar -xf - -C "${PROJ}"
    cd "${PROJ}" || return 1
    git_init
    commit_all "copy of the template"
    git remote add origin https://github.com/someone/my-project.git
}

init_project() {
    just init-project
}

TEMPLATE_ONLY=(
    base-image
    .github/workflows/template-ci.yml
    .github/workflows/base-image.yml
    .github/rulesets/template-main.json
    .github/rulesets/template-base-image-tags.json
    .github/rulesets/template-release-tags.json
    docs/specs/0001-agent-published-prs.md
    docs/specs/0002-agent-agnostic-guards.md
    docs/specs/0003-project-configuration.md
    scripts/build-base-image.sh
    scripts/build-base-image.ps1
    scripts/template
    explainer
    docs/reviews
    tasks/template-repo-task
    tests
    template.just
    .agentic-template
)

@test "removes every template-only path and keeps the project scaffold" {
    run init_project
    [ "${status}" -eq 0 ]
    for path in "${TEMPLATE_ONLY[@]}"; do
        [ ! -e "${path}" ] || fail "still present after init-project: ${path}"
    done
    for path in justfile AGENTS.md CLAUDE.md .devcontainer/Dockerfile .github/workflows/ci.yml \
        .github/rulesets/main.json docs/specs/0000-template.md docs/specs/README.md scripts/setup-github.sh \
        .githooks/pre-push scripts/task-workflow.sh scripts/herdr-start.sh scripts/validate-jsonc.js \
        .agenticwork.json scripts/agent-config.sh \
        tasks/001-configure-project-toolchain.md tasks/README.md docs/adr; do
        [ -e "${path}" ] || fail "missing after init-project: ${path}"
    done
}

@test "writes a project README pinned to the base image tag and a github-actions-only dependabot" {
    local tag
    tag="$(sed -n 's/^ARG BASE_IMAGE_TAG=//p' .devcontainer/Dockerfile | head -n 1)"
    init_project
    grep -qx '# my-project' README.md
    grep -Fq "agentic-work-base:${tag}" README.md
    grep -Fq "base-image/v${tag}" README.md
    grep -q 'package-ecosystem: "github-actions"' .github/dependabot.yml
    [ "$(grep -c 'package-ecosystem' .github/dependabot.yml)" -eq 1 ]
}

@test "leaves a justfile without template recipes that still parses" {
    init_project
    run just --list
    [ "${status}" -eq 0 ]
    assert_output_contains "handoff"
    assert_output_lacks "check-template"
    assert_output_lacks "init-project"
}

@test "keeps a project configuration that the derived project's gate accepts" {
    init_project
    run just validate-config
    [ "${status}" -eq 0 ]
    assert_output_contains ".agenticwork.json is valid"
}

@test "refuses when origin points at AgenticWork_Base (https and ssh forms)" {
    local url
    for url in https://github.com/mLuca/AgenticWork_Base.git git@github.com:mLuca/AgenticWork_Base \
        https://github.com/fork/agenticwork_base/; do
        git remote set-url origin "${url}"
        run init_project
        [ "${status}" -ne 0 ] || fail "init-project ran with origin ${url}"
        assert_output_contains "refusing to strip the AgenticWork_Base template itself"
    done
    [ -d base-image ] && [ -f template.just ] && [ -f .agentic-template ]
    [ -z "$(git status --porcelain)" ]
}

@test "does not refuse a project whose name merely contains AgenticWork_Base" {
    git remote set-url origin https://github.com/someone/AgenticWork_Base-fork.git
    run init_project
    [ "${status}" -eq 0 ]
}

@test "refuses when the .agentic-template marker is missing" {
    rm .agentic-template && commit_all "no marker"
    run init_project
    [ "${status}" -ne 0 ]
    assert_output_contains ".agentic-template marker not found"
    [ -d base-image ] && [ -d tests ]
}

@test "a second run fails cleanly because the template recipes are gone" {
    init_project
    run init_project
    [ "${status}" -ne 0 ]
}
