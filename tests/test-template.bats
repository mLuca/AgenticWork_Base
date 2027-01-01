#!/usr/bin/env bats
# scripts/template/test-template.sh (`just test-template`, tpl-077): runs several bats files at a time and
# stays as strict as one bats run. Here it runs small suites that each test writes itself.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    mkdir suite bin
    unset TEST_JOBS
    RUNNER="${REPO_ROOT}/scripts/template/test-template.sh"
}

teardown() {
    [ -z "${RUNNER_PID:-}" ] || kill -KILL "${RUNNER_PID}" 2>/dev/null || true
}

# suite_file <name>: stdin as suite/<name>.bats; TEST at the start of a line stands for the test keyword,
# which bats would otherwise replace in this file as well.
suite_file() { sed "s/^TEST /@""test /" > "suite/$1.bats"; }

passing_file() { printf 'TEST "%s one" { true; }\nTEST "%s two" { true; }\n' "$1" "$1" | suite_file "$1"; }

runner() { bash "${RUNNER}" suite; }

@test "passing files pass, and the end shows how many tests ran" {
    passing_file a
    passing_file b
    run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "a.bats"
    assert_output_contains "b.bats"
    [[ "${lines[-1]}" == *"4 tests in 2 files"*"0 failed"* ]] || fail "${output}"
}

@test "a failing file fails the run, is shown whole and hides no other file" {
    passing_file a
    suite_file bad <<'BATS'
TEST "bad: this one passes" { true; }
TEST "bad: this one fails" { echo "the reason"; false; }
TEST "bad: this one runs after it" { true; }
BATS
    passing_file z
    # One at a time, so that a runner that stops at the first failure can't have started the rest.
    TEST_JOBS=1 run runner
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "ok 1 bad: this one passes"
    assert_output_contains "not ok 2 bad: this one fails"
    assert_output_contains "# the reason"
    assert_output_contains "ok 3 bad: this one runs after it"
    grep -q '^ *ok .*a\.bats' <<<"${output}" || fail "${output}"
    grep -q '^ *ok .*z\.bats' <<<"${output}" || fail "${output}"
    grep -q '^ *FAILED .*bad\.bats' <<<"${output}" || fail "${output}"
    [[ "${lines[-1]}" == *"7 tests in 3 files"*"1 failed"*"bad.bats"* ]] || fail "${output}"
}

@test "files that crash fail the run without hiding the others" {
    passing_file a
    printf 'if then\n' | suite_file syntax
    # The parent of a test runs the file; its parent runs the suite.
    suite_file killed <<'BATS'
TEST "killed: before" { true; }
TEST "killed: the process of the file dies" { kill -KILL "${PPID}"; }
TEST "killed: never runs" { true; }
BATS
    suite_file gone <<'BATS'
TEST "gone: bats itself dies" { kill -KILL -- "-$(ps -o pgid= "$$" | tr -d ' ')"; }
BATS
    run runner
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "syntax error"
    assert_output_contains "ok 1 killed: before"
    grep -q '^ *ok .*a\.bats' <<<"${output}" || fail "${output}"
    for name in syntax killed gone; do
        grep -q "^ *FAILED .*${name}\.bats" <<<"${output}" || fail "${name} did not fail:" "${output}"
    done
    [[ "${lines[-1]}" == *"in 4 files"*"3 failed"* ]] || fail "${output}"
}

# A bats that ends early but reports success, whatever the reason.
@test "a file that ran fewer tests than it has fails, even with exit code 0" {
    passing_file a
    printf '#!/usr/bin/env bash\nprintf "1..3\\nok 1 x\\nok 2 y\\n"\n' > bin/bats
    chmod +x bin/bats
    PATH="${PWD}/bin:${PATH}" run runner
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "2 of 3 tests ran"
}

@test "a file without tests is an error, also when bats accepts it" {
    passing_file a
    printf '# TODO\n' | suite_file empty
    run runner
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    grep -q '^ *FAILED .*empty\.bats' <<<"${output}" || fail "${output}"
    grep -q '^ *ok .*a\.bats' <<<"${output}" || fail "${output}"

    printf '#!/usr/bin/env bash\necho 1..0\n' > bin/bats
    chmod +x bin/bats
    PATH="${PWD}/bin:${PATH}" run runner
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "no tests"
}

@test "a folder without bats files is an error" {
    run runner
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "no bats files"
}

@test "skipped tests are counted and named" {
    suite_file a <<'BATS'
TEST "a: runs" { true; }
TEST "a: does not" { skip "no tool"; }
BATS
    run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "a: does not # skip no tool"
    [[ "${lines[-1]}" == *"2 tests in 1 files"*"1 skipped"* ]] || fail "${output}"
}

@test "files run at the same time" {
    # Each file waits for the other one, so one after the other neither could pass.
    mkfifo one two
    export MEET="${PWD}"
    suite_file a <<'BATS'
TEST "a meets b" { echo hi > "${MEET}/one" & timeout 20 cat "${MEET}/two"; }
BATS
    suite_file b <<'BATS'
TEST "b meets a" { echo hi > "${MEET}/two" & timeout 20 cat "${MEET}/one"; }
BATS
    TEST_JOBS=2 run runner
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "TEST_JOBS=1 runs one file at a time" {
    export TRACE="${PWD}/trace"
    for name in a b c; do
        suite_file "${name}" <<'BATS'
setup_file() { echo start >> "${TRACE}"; }
teardown_file() { echo end >> "${TRACE}"; }
TEST "x" { true; }
BATS
    done
    TEST_JOBS=1 run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(paste -sd' ' trace)" = "start end start end start end" ] || fail "$(cat trace)"
}

@test "files tagged slow start first, then the largest" {
    export TRACE="${PWD}/trace"
    trace_file() { { cat; printf 'TEST "x" { echo %s >> "${TRACE}"; }\n' "$1"; } | suite_file "$1"; }
    trace_file small < /dev/null
    printf '# %0200d\n' 0 | trace_file large
    printf '# bats file_tags=x, slow\n' | trace_file tagged
    TEST_JOBS=1 run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(paste -sd' ' trace)" = "tagged large small" ] || fail "$(cat trace)"
}

@test "by default as many files as there are cores, at most 12; TEST_JOBS changes it" {
    passing_file a
    printf '#!/usr/bin/env bash\necho "${CORES}"\n' > bin/nproc
    chmod +x bin/nproc
    export PATH="${PWD}/bin:${PATH}"
    CORES=2 run runner
    assert_output_contains " 2 at a time"
    CORES=12 run runner
    assert_output_contains " 12 at a time"
    CORES=64 run runner
    assert_output_contains " 12 at a time"
    CORES=2 TEST_JOBS=16 run runner
    assert_output_contains " 16 at a time"
    for jobs in 0 -1 two 1.5 08; do
        TEST_JOBS="${jobs}" run runner
        [ "${status}" -eq 1 ] || fail "TEST_JOBS=${jobs}: exit ${status}" "${output}"
        assert_output_contains "TEST_JOBS"
        assert_output_lacks "at a time"
    done
}

@test "a stopped run stops its tests as well, and lets them clean up" {
    mkfifo ready
    exec {ready_fd}<>ready   # both ways, so that opening it doesn't wait for a test that never starts
    export MEET="${PWD}"
    # bats ends a test because its foreground command dies of the SIGINT, so that command reports itself:
    # a signal just before it starts would only be noticed after it.
    suite_file a <<'BATS'
teardown() { echo cleaned > "${MEET}/cleaned"; }
TEST "waits" { bash -c 'echo "$$" > "${MEET}/ready"; exec sleep 300'; }
BATS
    local signal pid rc
    for signal in INT TERM; do
        rm -f cleaned
        # `set -m`, because a background job of a script would otherwise ignore SIGINT.
        set -m
        bash "${RUNNER}" suite > log 2>&1 3>&- {ready_fd}>&- &
        RUNNER_PID=$!
        set +m
        read -r -t 20 -u "${ready_fd}" pid || fail "the test did not start:" "$(cat log)"
        kill "-${signal}" "${RUNNER_PID}"
        timeout 30 tail --pid="${RUNNER_PID}" -f /dev/null || fail "${signal}: the runner still runs"
        rc=0
        wait "${RUNNER_PID}" || rc=$?
        [ "${rc}" -eq "$((128 + $(kill -l "${signal}")))" ] || fail "${signal}: exit ${rc}" "$(cat log)"
        ! kill -0 "${pid}" 2>/dev/null || fail "${signal}: the test still runs"
        [ -e cleaned ] || fail "${signal}: no teardown:" "$(cat log)"
    done
}

@test "just test-template runs this runner on tests/" {
    run just --justfile "${REPO_ROOT}/justfile" --working-directory "${REPO_ROOT}" --show test-template
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "scripts/template/test-template.sh tests"
}
