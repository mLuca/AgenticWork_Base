#!/usr/bin/env bats
# .githooks/pre-push: soft guard against pushes to main/master and force pushes (ADR-0004, ADR-0009).

setup() {
    load test_helper
    HOOK="${REPO_ROOT}/.githooks/pre-push"
    cd "${BATS_TEST_TMPDIR}" || return 1
    git init -q --bare remote.git
    git_init work
    cd work || return 1
    git remote add origin ../remote.git
    echo one > file && commit_all "one"
    # Seed the remote without the hook so main/master exist there.
    git push -q origin main main:master
    git switch -q -c task/1-x
    echo two >> file && commit_all "two"
}

# push with the tracked hook active (like the devcontainer's includeIf rule does).
hooked_push() {
    git -c core.hooksPath="${REPO_ROOT}/.githooks" push "$@"
}

ZERO=0000000000000000000000000000000000000000

@test "allows pushing a new feature branch" {
    run hooked_push origin task/1-x
    [ "${status}" -eq 0 ]
}

@test "allows a fast-forward push to an existing feature branch" {
    hooked_push -q origin task/1-x
    echo three >> file && commit_all "three"
    run hooked_push origin task/1-x
    [ "${status}" -eq 0 ]
}

@test "allows deleting a feature branch" {
    hooked_push -q origin task/1-x
    run hooked_push origin :task/1-x
    [ "${status}" -eq 0 ]
}

@test "blocks a push to main" {
    run hooked_push origin task/1-x:main
    [ "${status}" -ne 0 ]
    assert_output_contains "Direct push/delete to refs/heads/main is blocked"
    [ "$(git rev-parse origin/main)" = "$(git -C ../remote.git rev-parse main)" ]
}

@test "blocks a push to master" {
    run hooked_push origin task/1-x:master
    [ "${status}" -ne 0 ]
    assert_output_contains "refs/heads/master is blocked"
}

@test "blocks deleting main" {
    run hooked_push origin :main
    [ "${status}" -ne 0 ]
    assert_output_contains "refs/heads/main is blocked"
    git -C ../remote.git rev-parse --verify -q main
}

@test "blocks a force push to a feature branch" {
    hooked_push -q origin task/1-x
    git commit -q --amend -m "rewritten"
    run hooked_push --force origin task/1-x
    [ "${status}" -ne 0 ]
    assert_output_contains "Non-fast-forward (force) push to refs/heads/task/1-x is blocked"
}

@test "asks to fetch first when the remote tip is not present locally" {
    local sha missing
    sha="$(git rev-parse HEAD)"
    missing="1111111111111111111111111111111111111111"
    run bash "${HOOK}" origin ../remote.git <<<"refs/heads/task/1-x ${sha} refs/heads/task/1-x ${missing}"
    [ "${status}" -ne 0 ]
    assert_output_contains "is not present locally"
    assert_output_contains "Fetch first"
    assert_output_lacks "force"
}

@test "ignores blank input lines and accepts a new branch (zero remote sha)" {
    local sha
    sha="$(git rev-parse HEAD)"
    run bash "${HOOK}" origin ../remote.git <<<$'\n'"refs/heads/task/1-x ${sha} refs/heads/task/1-x ${ZERO}"
    [ "${status}" -eq 0 ]
}
