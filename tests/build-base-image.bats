#!/usr/bin/env bats
# scripts/build-base-image.sh: arguments, the tag guard and the `docker build` call (with a stubbed docker).

setup() {
    load test_helper
    unset IMAGE_NAME
    export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
    : > "${DOCKER_LOG}"
    mkdir -p "${BATS_TEST_TMPDIR}/bin"
    # Logs each call on one line. `docker images -q` prints $STUB_IMAGE_ID (empty: no such tag yet).
    cat > "${BATS_TEST_TMPDIR}/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "${DOCKER_LOG}"
[ "$1" != images ] || printf '%s' "${STUB_IMAGE_ID:-}"
STUB
    chmod +x "${BATS_TEST_TMPDIR}/bin/docker"
    export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"

    R="${BATS_TEST_TMPDIR}/repo"
    git_init "${R}"
    cd "${R}" || return 1
    mkdir -p base-image scripts
    cp "${REPO_ROOT}/scripts/build-base-image.sh" scripts/
    printf '1.2.3\n' > base-image/VERSION
    commit_all "init"
}

build() {
    bash scripts/build-base-image.sh "$@"
}

# The logged `docker build` call.
build_call() {
    grep '^build ' "${DOCKER_LOG}"
}

@test "builds the version from base-image/VERSION with the cache by default" {
    run build
    [ "${status}" -eq 0 ] || fail "${output}"
    [[ "$(build_call)" == *" -t agentic-work-base:1.2.3 -t agentic-work-base:latest "* ]] || fail "$(build_call)"
    [[ "$(build_call)" != *--no-cache* ]] || fail "$(build_call)"
}

@test "--no-cache reaches docker build, before or after the version and with --force" {
    local args
    for args in "--no-cache" "--no-cache 2.0.0" "2.0.0 --no-cache" "2.0.0 --force --no-cache"; do
        : > "${DOCKER_LOG}"
        # shellcheck disable=SC2086 # one word per argument
        run build ${args}
        [ "${status}" -eq 0 ] || fail "${args}: ${output}"
        [[ " $(build_call) " == *" --no-cache "* ]] || fail "${args}: $(build_call)"
    done
    [[ "$(build_call)" == *" -t agentic-work-base:2.0.0 "* ]] || fail "$(build_call)"
}

@test "a second version exits 2 without calling docker" {
    run build 2.0.0 2.0.1
    [ "${status}" -eq 2 ]
    assert_output_contains "2.0.1"
    [ ! -s "${DOCKER_LOG}" ] || fail "$(cat "${DOCKER_LOG}")"
    run build 2.0.0 --force 2.0.1
    [ "${status}" -eq 2 ]
    [ ! -s "${DOCKER_LOG}" ] || fail "$(cat "${DOCKER_LOG}")"
}

@test "an unknown option exits 2 without calling docker" {
    run build --nocache
    [ "${status}" -eq 2 ]
    assert_output_contains "--nocache"
    [ ! -s "${DOCKER_LOG}" ]
}

@test "--no-cache does not replace an existing tag without --force" {
    export STUB_IMAGE_ID=abc123
    run build --no-cache
    [ "${status}" -eq 1 ]
    assert_output_contains "already exists"
    run build_call
    [ "${status}" -ne 0 ]
    run build --no-cache --force
    [ "${status}" -eq 0 ]
}
