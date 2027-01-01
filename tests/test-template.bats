#!/usr/bin/env bats
# scripts/template/test-template.sh (`just test-template`, tpl-077): runs several bats files at a time and
# stays as strict as one bats run. Here it runs small suites that each test writes itself.
# Also the limit for the number of tests in each file of tests/ (tpl-085).

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    mkdir suite bin
    unset TEST_JOBS TEST_ALONE_SECONDS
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

# A file is the smallest unit that runs in parallel, so the whole suite waits for one that grows too big.
MAX_TESTS=50
# The files that had more when the limit came, with their number of tests. It may only go down.
BIG_FILES=(agent-flow.bats=89 agent-github.bats=88 task-workflow.bats=77 herdr-start.bats=54)

# check_file_sizes <folder> [<file>=<its own limit>...]: name every file with too many tests, and every
# entry of the list that is out of date.
check_file_sizes() {
    local folder="$1" entry path name count limit rc=0
    local -A limits=()
    shift
    for entry in "$@"; do
        limits["${entry%=*}"]="${entry##*=}"
        [ -f "${folder}/${entry%=*}" ] && continue
        echo "${entry%=*} is gone: remove it from BIG_FILES in tests/test-template.bats."
        rc=1
    done
    for path in "${folder}"/*.bats; do
        name="${path##*/}"
        count="$(grep -cE '^[[:blank:]]*@test[[:blank:]]' "${path}" || true)"
        limit="${limits[${name}]:-${MAX_TESTS}}"
        if [ "${count}" -gt "${limit}" ]; then
            echo "${name} has ${count} tests, more than its limit of ${limit}: split it by topic, with the shared setup in a helper. Don't merge tests."
        elif [ -n "${limits[${name}]:-}" ] && [ "${count}" -le "${MAX_TESTS}" ]; then
            echo "${name} has only ${count} tests now: remove it from BIG_FILES in tests/test-template.bats."
        elif [ -n "${limits[${name}]:-}" ] && [ "${count}" -lt "${limit}" ]; then
            echo "${name} has only ${count} tests now: lower its number in BIG_FILES in tests/test-template.bats to ${count}."
        else
            continue
        fi
        rc=1
    done
    return "${rc}"
}

# file_with <number of tests> <name>
file_with() { local i; for ((i = 1; i <= $1; i++)); do echo "TEST \"$i\" { true; }"; done | suite_file "$2"; }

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

@test "the end names the three slowest files, or all if there are fewer" {
    passing_file a
    run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    grep -qE '^==> Slowest files: suite/a\.bats \([0-9]+ s\)$' <<<"${output}" || fail "${output}"

    suite_file b <<<'TEST "b" { sleep 1; }'
    suite_file c <<<'TEST "c" { sleep 2; }'
    suite_file d <<<'TEST "d" { sleep 2; false; }'
    TEST_JOBS=4 run runner
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "not ok 1 d"
    # Compared with the time on each file's own line, because a busy machine can change the order.
    local named times
    named="$(sed -n 's/^==> Slowest files: //p' <<<"${output}" | sed 's/), /)\n/g')"
    [ "$(wc -l <<<"${named}")" -eq 3 ] || fail "${output}"
    while read -r file time _; do
        grep -qE "^ +(ok|FAILED) +${file} \(.*, ${time#(} s\)$" <<<"${output}" || fail "${file} ${time}" "${output}"
    done <<<"${named}"
    times="$(sed -nE 's/^ +(ok|FAILED) .*, ([0-9]+) s\)$/\2/p' <<<"${output}" | sort -rn | head -n 3)"
    [ "$(sed -E 's/.*\(([0-9]+) s\)/\1/' <<<"${named}")" = "${times}" ] || fail "${output}"
}

# alone_at_the_end <last command of b>: b starts first, runs 1 s beside a, and 1 s more after the runner
# has seen the end of a.
alone_at_the_end() {
    export LOG="${PWD}/log"
    suite_file a <<<'TEST "a" { sleep 1; }'
    # printf, because bats would take a line with the tag for one of this file.
    printf '# bats file_tags=slow\nTEST "b" { %s; sleep 1; %s; }\n' \
        'timeout 20 bash -c '\''until grep -q "ok .*a.bats" "${LOG}"; do sleep 0.1; done'\' "$1" | suite_file b
}

@test "a note names the file that ran alone at the end, and for how long" {
    alone_at_the_end true
    TEST_JOBS=2 TEST_ALONE_SECONDS=1 runner > log || fail "$(cat log)"
    local total alone
    total="$(sed -nE 's/^ +ok +suite\/b\.bats \(.*, ([0-9]+) s\)$/\1/p' log)"
    alone="$(sed -nE 's/^==> Note: suite\/b\.bats ran alone for the last ([0-9]+) s.*/\1/p' log)"
    [ -n "${alone}" ] || fail "$(cat log)"
    { [ "${alone}" -ge 1 ] && [ "${alone}" -lt "${total}" ]; } || fail "$(cat log)"
    [[ "$(tail -n 1 log)" == *"2 tests in 2 files"*"0 failed"* ]] || fail "$(cat log)"
}

@test "the note neither hides a failed test nor changes the exit code" {
    alone_at_the_end false
    local rc=0
    TEST_JOBS=2 TEST_ALONE_SECONDS=1 runner > log || rc=$?
    [ "${rc}" -eq 1 ] || fail "exit ${rc}" "$(cat log)"
    grep -q '^==> Note: suite/b\.bats' log || fail "$(cat log)"
    grep -q '^not ok 1 b' log || fail "$(cat log)"
    [[ "$(tail -n 1 log)" == *"1 failed"*"b.bats"* ]] || fail "$(cat log)"
}

@test "no note for an even suite, a single file or TEST_JOBS=1" {
    passing_file a
    TEST_JOBS=2 TEST_ALONE_SECONDS=0 run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "Note:"
    passing_file b
    TEST_JOBS=1 TEST_ALONE_SECONDS=0 run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "Note:"
    # With the real 30 s, which even a busy machine doesn't reach here.
    TEST_JOBS=2 run runner
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "Note:"
}

@test "TEST_ALONE_SECONDS must be a whole number" {
    passing_file a
    for seconds in -1 x 1.5 08; do
        TEST_ALONE_SECONDS="${seconds}" run runner
        [ "${status}" -eq 1 ] || fail "${seconds}: exit ${status}" "${output}"
        assert_output_contains "TEST_ALONE_SECONDS"
    done
}

@test "the limit: 50 tests in a file pass, 51 fail" {
    file_with 50 a
    run check_file_sizes suite
    [ "${status}" -eq 0 ] || fail "${output}"
    file_with 51 b
    run check_file_sizes suite
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "b.bats has 51 tests, more than its limit of 50: split it by topic"
    assert_output_lacks "a.bats"
}

@test "the limit of a listed file is its own number, which may only go down" {
    file_with 60 a
    run check_file_sizes suite a.bats=60
    [ "${status}" -eq 0 ] || fail "${output}"
    run check_file_sizes suite a.bats=59
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "a.bats has 60 tests, more than its limit of 59: split it by topic"
    run check_file_sizes suite a.bats=61
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "lower its number in BIG_FILES in tests/test-template.bats to 60"
    file_with 50 a
    run check_file_sizes suite a.bats=50
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "a.bats has only 50 tests now: remove it from BIG_FILES"
    run check_file_sizes suite gone.bats=60
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "gone.bats is gone: remove it from BIG_FILES in tests/test-template.bats"
}

@test "no file in tests/ has more tests than its limit" {
    run check_file_sizes "${REPO_ROOT}/tests" "${BIG_FILES[@]}"
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "just test-template runs this runner on tests/" {
    run just --justfile "${REPO_ROOT}/justfile" --working-directory "${REPO_ROOT}" --show test-template
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "scripts/template/test-template.sh tests"
}
