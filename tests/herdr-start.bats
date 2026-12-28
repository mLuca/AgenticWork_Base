#!/usr/bin/env bats
# scripts/herdr-start.sh host-IPC guard (ADR-0010, tpl-009): the Herdr server and every pane must
# not carry VS Code's forwarding handles, and a running server that does is refused.
# Which CLI runs in which pane: argument, environment, .agenticwork.json, built-in default (spec 0003 §4.1).
# `herdr` is a stub that records the server's environment (names only) and each pane command.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    # Hermetic against a VS Code terminal: start from an environment without any of the handles
    # under test; tests that need one set it explicitly.
    local var
    for var in REMOTE_CONTAINERS_IPC VSCODE_GIT_IPC_HANDLE VSCODE_IPC_HOOK_CLI GIT_ASKPASS SSH_ASKPASS SSH_AUTH_SOCK \
               $(compgen -e | grep -E '^VSCODE_GIT_ASKPASS_' || true); do
        unset "${var}"
    done
    export HERDR_STUB_DIR="${BATS_TEST_TMPDIR}/stub"
    mkdir -p "${HERDR_STUB_DIR}" bin
    cat > bin/herdr <<'EOF'
#!/usr/bin/env bash
d="${HERDR_STUB_DIR}"
case "$1:${2:-}" in
    workspace:list) [ -f "${d}/server-up" ] || exit 1; echo '{"result":{"workspaces":[]}}' ;;
    server:) env | cut -d= -f1 | sort > "${d}/server-env"; touch "${d}/server-up" ;;
    workspace:create) echo '{"result":{"root_pane":{"pane_id":"p1"}}}' ;;
    pane:split) n=$(( $(cat "${d}/splits" 2>/dev/null || echo 1) + 1 )); echo "${n}" > "${d}/splits"
                echo "{\"result\":{\"pane\":{\"pane_id\":\"p${n}\"}}}" ;;
    pane:rename) ;;
    pane:run) printf '%s\n' "$4" >> "${d}/pane-runs" ;;
    *) echo "herdr stub: unexpected: $*" >&2; exit 2 ;;
esac
EOF
    chmod +x bin/herdr
    export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
    # A throw-away project so REPO_ROOT (derived from the script's path) is not the real repo.
    git_init proj
    mkdir proj/scripts
    cp "${REPO_ROOT}/scripts/herdr-start.sh" "${REPO_ROOT}/scripts/agent-config.sh" proj/scripts/
    cp "${REPO_ROOT}/justfile" proj/
    (cd proj && commit_all "init")
    export AGENTIC_WORK_CONTAINER=1 WORKER_AGENT=shell REVIEWER_AGENT=shell
    export REVIEW_CLONE="${BATS_TEST_TMPDIR}/review-clone"
    FAKE_SERVER_PID=""
    # One path for every run in the container, so not below TMPDIR.
    HERDR_LOCK=/tmp/agenticwork-herdr-start-bats.lock
    HERDR_LOCK_FD=""
}

teardown() {
    if [ -n "${FAKE_SERVER_PID}" ]; then
        kill "${FAKE_SERVER_PID}" 2>/dev/null || true
        wait "${FAKE_SERVER_PID}" 2>/dev/null || true   # gone before the next test looks for servers
    fi
    unlock_herdr_servers   # only now: another run would still see the server
}

# herdr-start.sh inspects every `herdr server` in the container, so two bats runs at the same time
# would see each other's servers. Every test that starts or looks for one takes this lock first;
# teardown releases it. Start servers with `3>&- {HERDR_LOCK_FD}>&-`: one that outlives a killed
# test must not keep the lock (or bats's FD 3) open.
lock_herdr_servers() {
    [ -z "${HERDR_LOCK_FD}" ] || return 0   # this test already holds it
    local timeout="${HERDR_LOCK_TIMEOUT:-120}"
    exec {HERDR_LOCK_FD}>>"${HERDR_LOCK}" || fail "cannot open the lock file ${HERDR_LOCK}" || return 1
    if ! flock -w "${timeout}" "${HERDR_LOCK_FD}"; then
        unlock_herdr_servers
        fail "no lock on ${HERDR_LOCK} after ${timeout}s: another bats run still holds it"
    fi
}

unlock_herdr_servers() {
    [ -n "${HERDR_LOCK_FD:-}" ] || return 0
    exec {HERDR_LOCK_FD}>&-
    HERDR_LOCK_FD=""
}

start() {
    bash proj/scripts/herdr-start.sh "$@"
}

# Commit <json> as the project's .agenticwork.json on main.
project_config() {
    printf '%s\n' "$1" > proj/.agenticwork.json
    (cd proj && commit_all "config")
}

# assert_panes <worker> <reviewer>: the last start succeeded and launched these two CLIs.
assert_panes() {
    [ "${status}" -eq 0 ] || fail "exit ${status}: ${output}"
    local runs="${HERDR_STUB_DIR}/pane-runs"
    grep -Fq "=== WORKER ($1) |" "${runs}" || fail "Worker isn't $1:" "$(cat "${runs}")"
    grep -Fq "=== REVIEWER ($2) |" "${runs}" || fail "Reviewer isn't $2:" "$(cat "${runs}")"
    rm -rf "${HERDR_STUB_DIR:?}"/*   # ready for another start
}

# A process whose command line is exactly `herdr server`, whose environment holds only PATH and
# the given NAME=value pairs (nothing inherited from the caller's terminal).
fake_running_server() {
    lock_herdr_servers || return 1
    touch "${HERDR_STUB_DIR}/server-up"
    mkfifo server
    env -i PATH="${PATH}" "$@" bash -c 'exec -a herdr cat server' 3>&- {HERDR_LOCK_FD}>&- &
    FAKE_SERVER_PID=$!
    # Wait for this process's own exec, not for any `herdr server` in the container.
    local _
    for _ in $(seq 1 50); do
        [ "$(tr '\0' ' ' < "/proc/${FAKE_SERVER_PID}/cmdline" 2>/dev/null)" = "herdr server " ] && return 0
        sleep 0.1
    done
    fail "fake herdr server did not appear"
}

# A real server would decide the outcome of the reuse test instead of the fake. The lock comes
# first, so another run's fake isn't mistaken for a real one.
skip_if_real_herdr_server() {
    lock_herdr_servers || return 1
    if pgrep -f '^([^ ]*/)?herdr server$' >/dev/null; then
        skip "a real Herdr server is running in this container"
    fi
}

@test "starts the Herdr server without VS Code IPC handles (CLI and credential forwarding)" {
    export VSCODE_IPC_HOOK_CLI=/tmp/vscode-ipc-test.sock REMOTE_CONTAINERS_IPC=/tmp/rc.sock
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    [ -f "${HERDR_STUB_DIR}/server-env" ] || fail "server was not started"
    run grep -xE 'VSCODE_IPC_HOOK_CLI|REMOTE_CONTAINERS_IPC' "${HERDR_STUB_DIR}/server-env"
    [ "${status}" -ne 0 ] || fail "server inherited: ${output}"
}

@test "every pane unsets VSCODE_IPC_HOOK_CLI before anything else runs" {
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(wc -l < "${HERDR_STUB_DIR}/pane-runs")" -eq 3 ]
    local cmd prefix
    while IFS= read -r cmd; do
        prefix="${cmd%% && echo *}"
        [ "${prefix}" != "${cmd}" ] || fail "unexpected pane command: ${cmd}"
        run env VSCODE_IPC_HOOK_CLI=/tmp/x VSCODE_GIT_ASKPASS_NODE=/tmp/y bash -c "${prefix}; env | cut -d= -f1"
        [ "${status}" -eq 0 ] || fail "${output}"
        assert_output_lacks "VSCODE_IPC_HOOK_CLI"
        assert_output_lacks "VSCODE_GIT_ASKPASS_NODE"
        assert_output_contains "WORKER_PANE_ID"
    done < "${HERDR_STUB_DIR}/pane-runs"
}

@test "refuses to reuse a running Herdr server that carries VSCODE_IPC_HOOK_CLI" {
    fake_running_server VSCODE_IPC_HOOK_CLI=/tmp/vscode-ipc-test.sock
    run start
    [ "${status}" -ne 0 ]
    assert_output_contains "VSCODE_IPC_HOOK_CLI"
    assert_output_contains "just herdr-stop"
    [ ! -f "${HERDR_STUB_DIR}/pane-runs" ] || fail "panes were started"
}

@test "still refuses a running server that carries credential-forwarding variables" {
    fake_running_server REMOTE_CONTAINERS_IPC=/tmp/rc.sock
    run start
    [ "${status}" -ne 0 ]
    assert_output_contains "REMOTE_CONTAINERS_IPC"
}

@test "reuses a clean running Herdr server" {
    skip_if_real_herdr_server
    fake_running_server
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    [ ! -f "${HERDR_STUB_DIR}/server-env" ] || fail "started a second server"
    [ "$(wc -l < "${HERDR_STUB_DIR}/pane-runs")" -eq 3 ]
}

# --- the lock around fake servers (tpl-046) ----------------------------------------

@test "lock: a held lock fails with its path after the timeout instead of hanging" {
    lock_herdr_servers
    # A second run has no descriptor of its own yet, so it opens the lock file again.
    HERDR_LOCK_FD="" HERDR_LOCK_TIMEOUT=0.2 run lock_herdr_servers
    [ "${status}" -ne 0 ] || fail "took a lock that is already held"
    assert_output_contains "/tmp/agenticwork-herdr-start-bats.lock"
}

@test "lock: a fake server holds neither the lock nor bats's FD 3" {
    fake_running_server
    [ -n "${HERDR_LOCK_FD}" ] || fail "fake_running_server did not take the lock"
    local fds bats_fd3
    fds="$(readlink "/proc/${FAKE_SERVER_PID}/fd/"*)"
    bats_fd3="$(readlink "/proc/${BASHPID}/fd/3")"
    [ -n "${fds}" ] && [ -n "${bats_fd3}" ] || fail "could not read the open files"
    ! grep -Fx "${HERDR_LOCK}" <<<"${fds}" || fail "the fake server keeps the lock open"
    [ "$(readlink "/proc/${FAKE_SERVER_PID}/fd/3")" != "${bats_fd3}" ] || fail "the fake server keeps FD 3 open"
}

# --- which CLI runs in which pane ------------------------------------------------

@test "agents: argument, environment variable, config and built-in default win in this order" {
    unset WORKER_AGENT REVIEWER_AGENT
    run start
    assert_panes claude codex
    project_config '{"agents": {"worker": "codex", "reviewer": "agy"}}'
    run start
    assert_panes codex agy
    WORKER_AGENT=shell REVIEWER_AGENT=claude run start
    assert_panes shell claude
    WORKER_AGENT=shell REVIEWER_AGENT=claude run start agy codex
    assert_panes agy codex
}

@test "agents: each pane resolves on its own, and an empty value counts as not given" {
    unset WORKER_AGENT REVIEWER_AGENT
    project_config '{"agents": {"reviewer": "agy"}}'
    run start shell
    assert_panes shell agy
    run start "" shell
    assert_panes claude shell
    WORKER_AGENT=codex REVIEWER_AGENT="" run start "" ""
    assert_panes codex agy
}

@test "agents: just herdr-start passes its arguments on and keeps an exported variable" {
    unset WORKER_AGENT REVIEWER_AGENT
    project_config '{"agents": {"worker": "codex", "reviewer": "agy"}}'
    run just --justfile proj/justfile herdr-start
    assert_panes codex agy
    WORKER_AGENT=shell run just --justfile proj/justfile herdr-start
    assert_panes shell agy
    WORKER_AGENT=shell run just --justfile proj/justfile herdr-start claude codex
    assert_panes claude codex
}

@test "agents: an invalid config on main stops the start with the reader's message" {
    unset WORKER_AGENT REVIEWER_AGENT
    project_config '{"agents": {"worker": "cluade"}}'
    run just --justfile proj/justfile herdr-start
    [ "${status}" -ne 0 ]
    assert_output_contains '"agents.worker": must be one of'
    [ ! -f "${HERDR_STUB_DIR}/server-env" ] || fail "the server was started"
    # Also when only the Reviewer still needs the config.
    run just --justfile proj/justfile herdr-start claude
    [ "${status}" -ne 0 ]
    assert_output_contains '"agents.worker": must be one of'
}

@test "agents: the config accepts exactly the CLIs that herdr-start can launch" {
    local launchable accepted name
    run start no-such-cli
    [ "${status}" -eq 1 ]
    launchable="$(sed -n 's/^ERROR: Unknown agent .*Supported values: //p' <<<"${output}" | sed 's/ | /\n/g' | sort)"
    printf '{"agents": {"worker": "no-such-cli"}}\n' > invalid.json
    run bash "${REPO_ROOT}/scripts/agent-config.sh" validate invalid.json
    [ "${status}" -eq 1 ]
    accepted="$(sed -n 's/.*"agents.worker": must be one of \(.*\), not .*/\1/p' <<<"${output}" | sed 's/, /\n/g' | sort)"
    [ -n "${accepted}" ] || fail "no CLI names in: ${output}"
    [ "${launchable}" = "${accepted}" ] || fail "herdr-start launches:" "${launchable}" "the config accepts:" "${accepted}"
    # The names in the message are the ones that really start.
    while IFS= read -r name; do
        run start "${name}" "${name}"
        assert_panes "${name}" "${name}"
    done <<<"${accepted}"
}
