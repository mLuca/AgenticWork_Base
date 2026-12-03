#!/usr/bin/env bats
# `just check-explainer-drift` (tpl-006): explainer/index.html must name the Ubuntu release from
# base-image/Dockerfile and the image version from base-image/VERSION, with no stale ones.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    mkdir -p base-image explainer
    printf 'ARG X=1\nFROM ubuntu:26.04@sha256:abc AS base\n' > base-image/Dockerfile
    printf '0.2.1\n' > base-image/VERSION
}

drift() {
    just --justfile "${REPO_ROOT}/justfile" --working-directory "${PWD}" check-explainer-drift
}

page() {
    printf '<html>%s</html>\n' "$*" > explainer/index.html
}

CURRENT='Ubuntu 26.04 ... agentic-work-base:0.2.1 ... ARG BASE_IMAGE_TAG=0.2.1'

@test "passes when the Ubuntu release and image version are current" {
    page "${CURRENT}"
    run drift
    [ "${status}" -eq 0 ]
    assert_output_contains "Ubuntu 26.04"
    assert_output_contains "0.2.1"
}

@test "ignores unrelated version-like strings (tool versions, section numbers)" {
    page "${CURRENT} just 1.59.0 -> 1.60.0, section 2.4.1, actions v7.0.1"
    run drift
    [ "${status}" -eq 0 ]
}

@test "accepts the next patch version in upgrade examples" {
    page "${CURRENT} build agentic-work-base:0.2.2 then set BASE_IMAGE_TAG=0.2.2 and tag base-image/v0.2.2"
    run drift
    [ "${status}" -eq 0 ]
}

@test "fails on a stale Ubuntu release next to the current one, in any spelling" {
    local stale
    for stale in "Ubuntu 24.04" "ubuntu 24.04" "FROM docker.io/library/ubuntu:24.04@sha256:1"; do
        page "${CURRENT} ${stale}"
        run drift
        [ "${status}" -ne 0 ] || fail "accepted: ${stale}"
        assert_output_contains "24.04"
    done
}

@test "fails when the explainer never names the Ubuntu release" {
    page "agentic-work-base:0.2.1"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "does not mention Ubuntu 26.04"
}

@test "fails on a stale image version in any of the image-version spellings" {
    local stale
    for stale in "agentic-work-base:0.1.1" "BASE_IMAGE_TAG=0.1.2" "base-image/v0.1.0" "agentic-work-base:0.2.3"; do
        page "${CURRENT} ${stale}"
        run drift
        [ "${status}" -ne 0 ] || fail "accepted: ${stale}"
    done
}

@test "fails when the current image version is never mentioned" {
    page "Ubuntu 26.04 and agentic-work-base:<version>"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "does not mention the current image version 0.2.1"
}

@test "lists every stale reference with its line number" {
    printf '%s\n' "Ubuntu 26.04 agentic-work-base:0.2.1" "old: Ubuntu 24.04" "old: agentic-work-base:0.1.1" > explainer/index.html
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "2:"
    assert_output_contains "3:"
}

@test "fails clearly when base-image/Dockerfile has no ubuntu FROM line" {
    printf 'FROM debian:13\n' > base-image/Dockerfile
    page "${CURRENT}"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "could not read the Ubuntu release"
}

@test "the real explainer matches the real base image" {
    cd "${REPO_ROOT}"
    run just check-explainer-drift
    [ "${status}" -eq 0 ]
}
