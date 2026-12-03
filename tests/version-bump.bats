#!/usr/bin/env bats
# `just check-image-version-bump <base>`: base-image/ changes need a strictly increasing
# base-image/VERSION (ADR-0004), compared between commits only (tpl-005).

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    git_init repo
    cd repo || return 1
    mkdir base-image
    printf 'FROM ubuntu:26.04\n' > base-image/Dockerfile
    printf '0.2.1\n' > base-image/VERSION
    printf 'readme\n' > README.md
    commit_all "base"
    BASE="$(git rev-parse HEAD)"
}

bump() {
    just --justfile "${REPO_ROOT}/justfile" --working-directory "${PWD}" check-image-version-bump "$@"
}

@test "passes when base-image/ is unchanged" {
    echo more >> README.md && commit_all "docs"
    run bump "${BASE}"
    [ "${status}" -eq 0 ]
    assert_output_contains "base-image/ unchanged"
}

@test "fails when the Dockerfile changes without a VERSION bump" {
    echo "RUN true" >> base-image/Dockerfile && commit_all "edit"
    run bump "${BASE}"
    [ "${status}" -ne 0 ]
    assert_output_contains "did not strictly increase (0.2.1 -> 0.2.1)"
    assert_output_contains "base-image/Dockerfile"
}

@test "fails when VERSION decreases" {
    echo "RUN true" >> base-image/Dockerfile
    printf '0.2.0\n' > base-image/VERSION && commit_all "downgrade"
    run bump "${BASE}"
    [ "${status}" -ne 0 ]
    assert_output_contains "(0.2.1 -> 0.2.0)"
}

@test "passes on a strictly increasing VERSION (version sort, not string sort)" {
    echo "RUN true" >> base-image/Dockerfile
    printf '0.10.0\n' > base-image/VERSION && commit_all "bump"   # as strings, "0.10.0" < "0.2.1"
    run bump "${BASE}"
    [ "${status}" -eq 0 ]
    assert_output_contains "bumped 0.2.1 -> 0.10.0"
}

@test "passes when VERSION is new on the base side" {
    git rm -q base-image/VERSION && commit_all "no version yet"
    local base_without
    base_without="$(git rev-parse HEAD)"
    printf '0.1.0\n' > base-image/VERSION && commit_all "add version"
    run bump "${base_without}"
    [ "${status}" -eq 0 ]
    assert_output_contains "is new (0.1.0)"
}

@test "fails when base-image/ changed and HEAD has no VERSION" {
    echo "RUN true" >> base-image/Dockerfile
    git rm -q base-image/VERSION && commit_all "drop version"
    run bump "${BASE}"
    [ "${status}" -ne 0 ]
    assert_output_contains "HEAD has no (or an empty) base-image/VERSION"
}

@test "compares against the merge base of a diverged base ref" {
    git switch -q -c feature
    echo "RUN true" >> base-image/Dockerfile
    printf '0.3.0\n' > base-image/VERSION && commit_all "bump on feature"
    git switch -q main
    echo other >> README.md && commit_all "main moved on"
    git switch -q feature
    run bump main
    [ "${status}" -eq 0 ]
    assert_output_contains "bumped 0.2.1 -> 0.3.0"
}

@test "an unstaged VERSION bump does not rescue an unbumped commit" {
    echo "RUN true" >> base-image/Dockerfile && commit_all "edit without bump"
    printf '9.9.9\n' > base-image/VERSION   # left unstaged on purpose
    run bump "${BASE}"
    [ "${status}" -ne 0 ]
    assert_output_contains "(0.2.1 -> 0.2.1)"
}

@test "an unstaged VERSION revert does not fail a bumped commit" {
    echo "RUN true" >> base-image/Dockerfile
    printf '0.2.2\n' > base-image/VERSION && commit_all "bump"
    printf '0.2.1\n' > base-image/VERSION   # unstaged revert
    run bump "${BASE}"
    [ "${status}" -eq 0 ]
    assert_output_contains "bumped 0.2.1 -> 0.2.2"
}
