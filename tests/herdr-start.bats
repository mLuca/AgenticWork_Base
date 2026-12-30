#!/usr/bin/env bats
# scripts/herdr-start.sh host-IPC guard (ADR-0010, tpl-009): the Herdr server and every pane must
# not carry VS Code's forwarding handles, and a running server that does is refused.
# Which CLI runs in which pane: argument, environment, .agenticwork.json, built-in default (spec 0003 §4.1).
# `just herdr-add-worker` (--add-worker): another Worker pane in the running workspace (tpl-044).
# scripts/herdr-stop.sh, and workspaces that Herdr restored with resumed agents (tpl-050).
# The Reviewer's clone, the credential self-test, and the commands of the review-task skill (tpl-047).
# `herdr` is a stub that records the server's environment (names only) and each pane command; the tests
# at the end use the real one on a server of their own.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    # Hermetic against a VS Code terminal: start from an environment without any of the handles
    # under test; tests that need one set it explicitly.
    local var
    for var in REMOTE_CONTAINERS_IPC VSCODE_GIT_IPC_HANDLE VSCODE_IPC_HOOK_CLI GIT_ASKPASS SSH_ASKPASS SSH_AUTH_SOCK HERDR_PANE_ID \
               $(compgen -e | grep -E '^VSCODE_GIT_ASKPASS_' || true); do
        unset "${var}"
    done
    export HERDR_STUB_DIR="${BATS_TEST_TMPDIR}/stub"
    mkdir -p "${HERDR_STUB_DIR}" bin
    cat > bin/herdr <<'EOF'
#!/usr/bin/env bash
d="${HERDR_STUB_DIR}"
printf '%s\n' "$*" >> "${d}/calls"
if [ -f "${d}/fail" ] && [ "$1 ${2:-}" = "$(cat "${d}/fail")" ]; then echo "herdr stub: $1 $2 failed" >&2; exit 1; fi
case "$1:${2:-}" in
    workspace:list) [ -f "${d}/server-up" ] || exit 1
                    cat "${d}/workspaces.json" 2>/dev/null || echo '{"result":{"workspaces":[]}}' ;;
    workspace:close) jq -c --arg w "$3" 'del(.result.workspaces[] | select(.workspace_id == $w))' "${d}/workspaces.json" > "${d}/ws.tmp"
                     mv "${d}/ws.tmp" "${d}/workspaces.json" ;;
    status:server) # after a stop, `lingers` holds how many more times the server still answers
                   if [ ! -f "${d}/server-up" ] && [ "$(cat "${d}/lingers" 2>/dev/null || echo 0)" -gt 0 ]; then
                       echo $(( $(cat "${d}/lingers") - 1 )) > "${d}/lingers"; echo '{"running":true}'
                   elif [ -f "${d}/server-up" ]; then echo '{"running":true}'
                   else echo '{"running":false}'; fi ;;
    server:stop) rm "${d}/server-up" ;;
    pane:process-info) # procs-<pane>: the PIDs of its foreground processes
                       jq -Rsc '{result:{process_info:{foreground_processes:[split("\n")[] | select(. != "") | {pid: tonumber}]}}}' "${d}/procs-$4" ;;
    pane:list) # panes-late.json replaces panes.json from the third call on
               if [ -f "${d}/panes-late.json" ] && [ "$(grep -c '^pane list' "${d}/calls")" -ge 3 ]; then
                   cat "${d}/panes-late.json"
               else cat "${d}/panes.json"; fi ;;
    pane:close) ;;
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
    cp "${REPO_ROOT}"/scripts/{herdr-start,herdr-stop,agent-config}.sh proj/scripts/
    cp "${REPO_ROOT}/justfile" proj/
    (cd proj && commit_all "init")
    export AGENTIC_WORK_CONTAINER=1 WORKER_AGENT=shell REVIEWER_AGENT=shell
    export REVIEW_CLONE="${BATS_TEST_TMPDIR}/review-clone"
    FAKE_SERVER_PID=""
    AGENT_PIDS=()
    REAL_HERDR=""
    # One path for every run in the container, so not below TMPDIR.
    HERDR_LOCK=/tmp/agenticwork-herdr-start-bats.lock
    HERDR_LOCK_FD=""
}

teardown() {
    # Only set once the environment points at the test's own server.
    if [ -n "${REAL_HERDR}" ]; then herdr server stop >/dev/null 2>&1 || true; fi
    if [ "${#AGENT_PIDS[@]}" -gt 0 ]; then kill "${AGENT_PIDS[@]}" 2>/dev/null || true; fi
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

@test "starts the Herdr server without the peer variables of the pane it is run in" {
    # add-worker takes WORKER_PANE_ID as the sign that herdr-start started an agent; resumed ones get the server's.
    WORKER_PANE_ID=x1 REVIEWER_PANE_ID=x2 MONITOR_PANE_ID=x3 WORKER_REPO_ROOT=/x run start
    [ "${status}" -eq 0 ] || fail "${output}"
    run grep -xE 'WORKER_PANE_ID|REVIEWER_PANE_ID|MONITOR_PANE_ID|WORKER_REPO_ROOT|REVIEW_CLONE' "${HERDR_STUB_DIR}/server-env"
    [ "${status}" -eq 1 ] || fail "server inherited: ${output}"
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

@test "agents: settings for newer scripts stop the start, and each way out starts it" {
    unset WORKER_AGENT REVIEWER_AGENT
    old="$(git -C proj rev-parse HEAD)"
    teach_reader proj/scripts/agent-config.sh
    project_config '{"pr": {"new_key": true}, "agents": {"worker": "codex", "reviewer": "agy"}}'
    git -C proj update-ref refs/remotes/origin/main HEAD
    git -C proj reset -q --hard "${old}"
    run just --justfile proj/justfile herdr-start
    [ "${status}" -ne 0 ]
    assert_output_contains '"pr.new_key": unknown key'
    [ "$(way_out)" = "cd ${PWD}/proj && just sync-main" ] || fail "${output}"
    [ ! -f "${HERDR_STUB_DIR}/server-env" ] || fail "the server was started"
    # On another branch in the main checkout: name the CLIs.
    git -C proj switch -q -c human/work
    run just --justfile proj/justfile herdr-start
    [ "${status}" -ne 0 ]
    command="$(way_out | head -n 1)"
    [ "${command}" = "just herdr-start <worker> <reviewer>" ] || fail "${output}"
    [ "$(way_out | tail -n 1)" = "just herdr-add-worker <worker>" ] || fail "${output}"
    run just --justfile proj/justfile herdr-start claude agy
    assert_panes claude agy
    # After the sync the start reads the new settings.
    git -C proj switch -q main
    git -C proj merge -q --ff-only refs/remotes/origin/main
    run just --justfile proj/justfile herdr-start
    assert_panes codex agy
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

# --- herdr-add-worker (tpl-044) --------------------------------------------------

# workspaces <label>=<id>...: what `herdr workspace list` answers.
workspaces() {
    local spec out='[]'
    for spec in "$@"; do
        out="$(jq -c --arg l "${spec%%=*}" --arg w "${spec#*=}" '. + [{label: $l, workspace_id: $w}]' <<<"${out}")"
    done
    printf '{"result":{"workspaces":%s}}\n' "${out}" > "${HERDR_STUB_DIR}/workspaces.json"
}

# panes [--late] "<id> <workspace> <label> <cwd> [<agent>]"...: what `herdr pane list` answers.
panes() {
    local file=panes.json spec out='[]' id ws label cwd agent
    if [ "$1" = --late ]; then file=panes-late.json; shift; fi
    for spec in "$@"; do
        read -r id ws label cwd agent <<<"${spec}"
        # Like herdr, leave out `agent` where none runs.
        out="$(jq -c --arg i "${id}" --arg w "${ws}" --arg l "${label}" --arg c "${cwd}" --arg a "${agent}" \
            '. + [{pane_id: $i, workspace_id: $w, label: $l, cwd: $c} + if $a == "" then {} else {agent: $a} end]' <<<"${out}")"
    done
    printf '{"result":{"panes":%s}}\n' "${out}" > "${HERDR_STUB_DIR}/${file}"
}

# agent_process <pane> [NAME=value]...: the pane's foreground process, with only this environment.
agent_process() {
    local pane="$1"; shift
    env -i "$@" /bin/sleep 300 3>&- {HERDR_LOCK_FD}>&- &
    AGENT_PIDS+=("$!")
    echo "$!" > "${HERDR_STUB_DIR}/procs-${pane}"
    local _
    for _ in $(seq 1 50); do   # until its own exec: before that it has the environment of bats
        [ "$(tr '\0' ' ' < "/proc/$!/cmdline" 2>/dev/null)" = "/bin/sleep 300 " ] && return 0
        /bin/sleep 0.1
    done
    fail "the fake agent did not appear"
}

# workspace_up [NAME=value]...: the project's workspace as herdr-start leaves it, on a running server
# with this environment. The Reviewer's clone isn't at the default path.
workspace_up() {
    fake_running_server "$@" || return 1
    # The fake is the only server the script finds, whatever else runs in this container.
    printf '#!/usr/bin/env bash\necho %s\n' "${FAKE_SERVER_PID}" > bin/pgrep
    chmod +x bin/pgrep
    MAIN="$(cd proj && pwd -P)"
    CLONE="${BATS_TEST_TMPDIR}/custom-clone"
    WORKER="p1 w1 worker ${MAIN} claude"
    REVIEWER="p2 w1 reviewer ${CLONE} codex"
    MONITOR="p3 w1 monitor ${MAIN}"
    workspaces proj=w1
    panes "${WORKER}" "${REVIEWER}" "${MONITOR}"
    agent_process p2 WORKER_PANE_ID=p1 || return 1
    echo 3 > "${HERDR_STUB_DIR}/splits"   # the next pane is p4
    unset REVIEW_CLONE REVIEWER_AGENT
}

add_worker() { bash "${SCRIPT_DIR:-proj/scripts}/herdr-start.sh" --add-worker "$@"; }

# The options of the logged `herdr <call>`, e.g. `calls "pane split"`.
calls() { sed -n "s/^$1 *//p" "${HERDR_STUB_DIR}/calls"; }

# assert_added <pane> <label> <cli>: the last run added exactly this Worker.
assert_added() {
    [ "${status}" -eq 0 ] || fail "exit ${status}: ${output}"
    [ "$(calls 'pane split')" = "p1 --direction down --cwd ${MAIN} --no-focus" ] || fail "split:" "$(calls 'pane split')"
    [ "$(calls 'pane rename')" = "$1 $2" ] || fail "rename:" "$(calls 'pane rename')"
    [ "$(wc -l < "${HERDR_STUB_DIR}/pane-runs")" -eq 1 ] || fail "$(cat "${HERDR_STUB_DIR}/pane-runs")"
    grep -Fq "($3) |" "${HERDR_STUB_DIR}/pane-runs" || fail "CLI isn't $3:" "$(cat "${HERDR_STUB_DIR}/pane-runs")"
    [ -z "$(calls 'pane close')" ] || fail "closed a pane"
}

# assert_refused <text>: the last run stopped with this message and created nothing.
assert_refused() {
    [ "${status}" -ne 0 ] || fail "did not stop:" "${output}"
    assert_output_contains "$1"
    ! grep -E '^(pane (split|rename|run|close)|workspace (create|close)|server)' "${HERDR_STUB_DIR}/calls" || fail "changed something"
}

# assert_restart_advice: herdr-stop comes first, the manual close only for a server that others use too.
assert_restart_advice() {
    assert_output_contains "'just herdr-stop' and then 'just herdr-start'"
    assert_output_contains "herdr workspace close w1"
    [[ "${output%%herdr workspace close*}" == *"just herdr-stop"* ]] || fail "herdr-stop isn't recommended first:" "${output}"
}

forget() { rm -f "${HERDR_STUB_DIR}"/{calls,pane-runs}; }

# pane_env: what the new pane's shell exports, by running its command up to the banner.
pane_env() {
    local cmd
    cmd="$(cat "${HERDR_STUB_DIR}/pane-runs")"
    env "$@" bash -c "${cmd%% && echo *}; env | grep -E '^(WORKER_|REVIEW|MONITOR_|VSCODE_(IPC|GIT)|GIT_ASKPASS)' | LC_ALL=C sort"
}

@test "add-worker: splits a labeled Worker off the worker pane, with the first Worker's peers" {
    workspace_up
    run add_worker shell
    assert_added p4 worker-2 shell
    assert_output_contains "p4"
    assert_output_contains "Captain"
    assert_output_contains "just pick"
    run pane_env VSCODE_IPC_HOOK_CLI=/tmp/x GIT_ASKPASS=/tmp/y VSCODE_GIT_ASKPASS_NODE=/tmp/z
    [ "${output}" = "MONITOR_PANE_ID=p3
REVIEWER_PANE_ID=p2
REVIEW_CLONE=${CLONE}
WORKER_AGENT=shell
WORKER_PANE_ID=p4
WORKER_REPO_ROOT=${MAIN}" ] || fail "${output}"
    # The variables go before anything else runs.
    grep -q '^unset REMOTE_CONTAINERS_IPC ' "${HERDR_STUB_DIR}/pane-runs"
}

@test "add-worker: works without a monitor pane" {
    workspace_up
    panes "${WORKER}" "${REVIEWER}"
    MONITOR_PANE_ID=stale run add_worker shell
    assert_added p4 worker-2 shell
    run pane_env
    grep -qx 'MONITOR_PANE_ID=' <<<"${output}" || fail "${output}"
}

@test "add-worker: finds the main checkout from a task worktree and from any directory" {
    workspace_up
    git -C proj worktree add -q .worktrees/task-1 -b task/1
    SCRIPT_DIR=proj/.worktrees/task-1/scripts run add_worker shell
    assert_added p4 worker-2 shell
    forget
    mkdir elsewhere && cd elsewhere
    # Stale peers of another workspace in the caller's environment don't count.
    WORKER_PANE_ID=x1 REVIEWER_PANE_ID=x2 REVIEW_CLONE=/x WORKER_REPO_ROOT=/x SCRIPT_DIR=../proj/scripts run add_worker shell
    assert_added p5 worker-2 shell
    [[ "$(cat "${HERDR_STUB_DIR}/pane-runs")" != *"x1"* && "$(cat "${HERDR_STUB_DIR}/pane-runs")" != *"/x'"* ]]
}

@test "add-worker: takes the lowest free number from 2" {
    workspace_up
    panes "${WORKER}" "${REVIEWER}" "${MONITOR}" "p4 w1 worker-2 ${MAIN} claude"
    run add_worker shell
    assert_added p4 worker-3 shell
    forget
    panes "${WORKER}" "${REVIEWER}" "p5 w1 worker-3 ${MAIN} claude" "p6 w1 worker-10 ${MAIN}" "p7 w2 worker-2 /x"
    run add_worker shell
    assert_added p5 worker-2 shell
}

@test "add-worker: the CLI comes from the argument, WORKER_AGENT, the config, then the default" {
    workspace_up
    export REVIEWER_AGENT=no-such-cli   # not read in this mode
    unset WORKER_AGENT
    run just --justfile proj/justfile herdr-add-worker
    assert_added p4 worker-2 claude
    forget
    project_config '{"agents": {"worker": "codex"}}'
    run just --justfile proj/justfile herdr-add-worker
    assert_added p5 worker-2 codex
    forget
    export WORKER_AGENT=shell
    run just --justfile proj/justfile herdr-add-worker
    assert_added p6 worker-2 shell
    forget
    run just --justfile proj/justfile herdr-add-worker agy
    assert_added p7 worker-2 agy
    forget
    run add_worker no-such-cli
    assert_refused "Unknown agent 'no-such-cli'"
    run add_worker shell shell
    assert_refused "Usage"
}

@test "add-worker: leaves the Reviewer's clone alone" {
    workspace_up
    git clone -q proj "${CLONE}"
    local real
    real="$(command -v git)"
    printf '#!/usr/bin/env bash\necho "$PWD: $*" >> "%s/git-calls"\nexec "%s" "$@"\n' "${BATS_TEST_TMPDIR}" "${real}" > bin/git
    chmod +x bin/git
    hash -r
    run add_worker shell
    assert_added p4 worker-2 shell
    [ -s git-calls ] || fail "the wrapper saw no git call"
    ! grep -F "${CLONE}" git-calls || fail "ran git in the Reviewer's clone"
    [ ! -e "${CLONE}/.claude" ]
    [ ! -e /tmp/herdr-review/proj ] || fail "created the default clone"
}

@test "add-worker: refuses to put a Worker into the Reviewer's clone" {
    workspace_up
    CLONE="${BATS_TEST_TMPDIR}/review/proj"   # same folder name, as in /tmp/herdr-review/<project>
    git clone -q proj "${CLONE}"
    panes "${WORKER}" "p2 w1 reviewer ${CLONE} codex"
    SCRIPT_DIR="${CLONE}/scripts" run add_worker shell
    assert_refused "Reviewer's clone"
}

@test "add-worker: ignores the workspaces and labels of other projects" {
    workspace_up
    workspaces other=w2 proj=w1
    panes "x1 w2 worker /x claude" "x2 w2 reviewer /x claude" "x3 w2 monitor /x" "${WORKER}" "${REVIEWER}" "${MONITOR}"
    run add_worker shell
    assert_added p4 worker-2 shell
    forget
    panes "x1 w2 worker /x claude" "x2 w2 reviewer /x claude" "${WORKER}"
    run add_worker shell
    assert_refused "'reviewer'"
}

@test "add-worker: stops without a server, a workspace, or unique worker and reviewer labels" {
    run add_worker shell
    assert_refused "just herdr-start"
    AGENTIC_WORK_CONTAINER="" run add_worker shell
    assert_refused "outside an AgenticWork DevContainer"
    workspace_up
    workspaces other=w2
    run add_worker shell
    assert_refused "no Herdr workspace"
    workspaces proj=w1 proj=w2
    run add_worker shell
    assert_refused "w1 w2"
    workspaces proj=w1
    panes "${REVIEWER}" "${MONITOR}"
    run add_worker shell
    assert_refused "'worker'"
    panes "${WORKER}" "p9 w1 worker ${MAIN}" "${REVIEWER}"
    run add_worker shell
    assert_refused "'worker'"
    panes "${WORKER}" "${MONITOR}"
    run add_worker shell
    assert_refused "'reviewer'"
    panes "${WORKER}" "${REVIEWER}" "p9 w1 reviewer ${CLONE} agy"
    run add_worker shell
    assert_refused "'reviewer'"
    echo 'not json' > "${HERDR_STUB_DIR}/panes.json"
    run add_worker shell
    assert_refused "herdr pane list"
    echo 'pane list' > "${HERDR_STUB_DIR}/fail"
    run add_worker shell
    assert_refused "herdr pane list"
}

@test "add-worker: waits a few seconds for the Reviewer's agent, then stops" {
    workspace_up
    printf '#!/usr/bin/env bash\necho "$1" >> "%s/sleeps"\n' "${BATS_TEST_TMPDIR}" > bin/sleep
    chmod +x bin/sleep
    hash -r
    panes "${WORKER}" "p2 w1 reviewer ${CLONE}"
    run add_worker shell
    assert_refused "No agent runs in the 'reviewer' pane"
    assert_output_contains "wait a moment"
    assert_restart_advice
    local waited
    waited="$(awk '{ s += $1 } END { print s }' sleeps)"
    awk -v s="${waited}" 'BEGIN { exit !(s >= 3 && s <= 10) }' || fail "waited ${waited} s"
    forget
    panes --late "${WORKER}" "${REVIEWER}" "${MONITOR}"
    run add_worker shell
    assert_added p4 worker-2 shell
    [ "$(calls 'pane list' | wc -l)" -eq 3 ]
}

@test "add-worker: closes the new pane again when a later step fails" {
    workspace_up
    local step n=4
    for step in "pane rename" "pane run"; do
        echo "${step}" > "${HERDR_STUB_DIR}/fail"
        run add_worker shell
        [ "${status}" -ne 0 ] || fail "${step}: ${output}"
        [ "$(calls 'pane close')" = "p${n}" ] || fail "${step}: closed '$(calls 'pane close')'"
        assert_output_contains "closed"
        forget
        n=$((n + 1))
    done
    echo "pane split" > "${HERDR_STUB_DIR}/fail"
    run add_worker shell
    [ "${status}" -ne 0 ]
    [ -z "$(calls 'pane close')$(calls 'pane run')" ] || fail "went on after a failed split"
}

@test "add-worker: refuses a running server that carries a forwarding variable" {
    workspace_up VSCODE_IPC_HOOK_CLI=/tmp/vscode-ipc-test.sock
    run add_worker shell
    assert_refused "VSCODE_IPC_HOOK_CLI"
}

@test "add-worker: refuses a Reviewer that herdr-start did not start" {
    workspace_up
    # As Herdr resumes it: no variable of herdr-start.
    agent_process p2 REVIEWER_PANE_ID_X=p2 SOME_TOKEN=hunter2 NOTE=WORKER_PANE_ID=p1
    run add_worker shell
    assert_refused "was not started by 'just herdr-start'"
    assert_restart_advice
    assert_output_lacks hunter2
    # One process with the variable is enough: an agent's own child may run with a clean environment.
    agent_process p9 WORKER_PANE_ID=p1
    cat "${HERDR_STUB_DIR}/procs-p9" >> "${HERDR_STUB_DIR}/procs-p2"
    forget
    run add_worker shell
    assert_added p4 worker-2 shell
    assert_output_lacks hunter2
}

@test "add-worker: refuses if it can't tell who started the Reviewer" {
    workspace_up
    local unreadable
    /bin/sleep 0 & unreadable=$!
    wait "${unreadable}"   # a process that is gone
    echo "${unreadable}" > "${HERDR_STUB_DIR}/procs-p2"
    run add_worker shell
    assert_refused "was not started by 'just herdr-start'"
    : > "${HERDR_STUB_DIR}/procs-p2"
    run add_worker shell
    assert_refused "was not started by 'just herdr-start'"
    echo "pane process-info" > "${HERDR_STUB_DIR}/fail"
    run add_worker shell
    assert_refused "was not started by 'just herdr-start'"
}

# --- restored workspaces and herdr-stop (tpl-050) --------------------------------

@test "herdr-start: closes the workspaces that its new server restored, and no other project's" {
    workspaces proj=w1 other=w2 proj=w3
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "restored"
    [ "$(calls 'workspace close')" = $'w1\nw3' ] || fail "closed:" "$(calls 'workspace close')"
    [ "$(calls 'workspace create' | wc -l)" -eq 1 ]
    [ "$(wc -l < "${HERDR_STUB_DIR}/pane-runs")" -eq 3 ]
}

@test "herdr-start: stops if a restored workspace can't be closed" {
    workspaces proj=w1
    echo "workspace close" > "${HERDR_STUB_DIR}/fail"
    run start
    [ "${status}" -ne 0 ]
    assert_output_contains "herdr workspace close w1"
    [ -z "$(calls 'workspace create')" ] || fail "created a second workspace"
}

@test "herdr-start: refuses an existing workspace of a server that was already running" {
    workspace_up
    REVIEW_CLONE="${CLONE}" REVIEWER_AGENT=shell run start
    assert_refused "already exists (w1)"
}

@test "herdr-start: closes nothing if another server came first" {
    workspaces proj=w1
    # The server of a simultaneous start answers, and this one's exits.
    sed -i 's|^    server:) .*|    server:) touch "${d}/server-up"; exit 1 ;;|' bin/herdr
    run start
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "Another Herdr server"
    [ -z "$(calls 'workspace close')$(calls 'workspace create')" ] || fail "changed a workspace"
}

stop() { just --justfile proj/justfile herdr-stop; }

# assert_stopped <closed workspace>...: the last run closed exactly these, then stopped the server.
assert_stopped() {
    [ "${status}" -eq 0 ] || fail "exit ${status}: ${output}"
    [ "$(calls 'workspace close' | xargs)" = "$*" ] || fail "closed:" "$(calls 'workspace close')"
    [ "$(grep -E '^(workspace close|server stop)' "${HERDR_STUB_DIR}/calls" | tail -1)" = "server stop" ] || fail "$(cat "${HERDR_STUB_DIR}/calls")"
    [ ! -f "${HERDR_STUB_DIR}/server-up" ] || fail "the server is still up"
}

server_with() { forget; touch "${HERDR_STUB_DIR}/server-up"; workspaces "$@"; }

@test "herdr-stop: closes every workspace of the project and no other, then stops the server" {
    server_with proj=w1 other=w2 proj=w3
    run stop
    assert_stopped w1 w3
    assert_output_lacks WARNING
    server_with other=w2
    run stop
    assert_stopped
    assert_output_lacks WARNING
}

@test "herdr-stop: works from a task worktree" {
    git -C proj worktree add -q .worktrees/task-1 -b task/1
    server_with proj=w1 task-1=w2
    run just --justfile proj/.worktrees/task-1/justfile herdr-stop
    assert_stopped w1
}

@test "herdr-stop: without a running server it says so and exits 0" {
    run stop
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "No Herdr server is running"
    [ -z "$(calls 'server stop')" ] || fail "tried to stop one"
}

@test "herdr-stop: needs no valid config, and stops a server that carries forwarding variables" {
    project_config '{"agents": {"worker": "cluade"}}'
    fake_running_server VSCODE_IPC_HOOK_CLI=/tmp/vscode-ipc-test.sock
    workspaces proj=w1
    run stop
    assert_stopped w1
}

@test "herdr-stop: warns and still stops if the list can't be read or a close fails" {
    server_with proj=w1
    echo "workspace list" > "${HERDR_STUB_DIR}/fail"
    run stop
    assert_stopped
    assert_output_contains WARNING
    rm "${HERDR_STUB_DIR}/fail"
    server_with
    echo "not json" > "${HERDR_STUB_DIR}/workspaces.json"
    run stop
    assert_stopped
    assert_output_contains WARNING
    server_with proj=w1 proj=w3
    echo "workspace close" > "${HERDR_STUB_DIR}/fail"
    run stop
    assert_stopped w1 w3
    assert_output_contains "WARNING: Could not close the workspace w1"
}

@test "herdr-stop: still tries if the server's status can't be read" {
    server_with proj=w1
    echo "status server" > "${HERDR_STUB_DIR}/fail"
    run stop
    assert_stopped w1
}

@test "herdr-stop: fails if the server can't be stopped" {
    server_with proj=w1
    echo "server stop" > "${HERDR_STUB_DIR}/fail"
    run stop
    [ "${status}" -ne 0 ]
    assert_output_contains "ERROR"
}

@test "herdr-stop: returns only when the server is down" {
    server_with proj=w1
    echo 3 > "${HERDR_STUB_DIR}/lingers"
    run stop
    assert_stopped w1
    [ "$(cat "${HERDR_STUB_DIR}/lingers")" -eq 0 ] || fail "returned while the server still answered"
}

@test "herdr-stop: in a Herdr pane it prints first, then stops the server on its own" {
    export XDG_CONFIG_HOME="${BATS_TEST_TMPDIR}/config"
    mkdir -p config/herdr
    server_with proj=w1
    echo "workspace close" > "${HERDR_STUB_DIR}/fail"
    HERDR_PANE_ID=p3 run stop
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "this pane"
    assert_output_contains "${PWD}/config/herdr/herdr-stop.log"
    assert_output_lacks WARNING   # nobody could read it any more
    for _ in $(seq 1 50); do ! grep -q '^==> .*stopped' config/herdr/herdr-stop.log || break; sleep 0.1; done
    assert_stopped w1
    grep -q "WARNING: Could not close the workspace w1" config/herdr/herdr-stop.log || fail "$(cat config/herdr/herdr-stop.log)"
}

@test "herdr-start from a task worktree starts the main checkout's workspace" {
    git -C proj worktree add -q .worktrees/task-1 -b task/1
    run bash proj/.worktrees/task-1/scripts/herdr-start.sh
    [ "${status}" -eq 0 ] || fail "${output}"
    grep -qx "workspace create --cwd $(cd proj && pwd -P) --label proj --no-focus" "${HERDR_STUB_DIR}/calls" || fail "$(cat "${HERDR_STUB_DIR}/calls")"
}

@test "herdr-start outside a git checkout uses the script's folder" {
    rm -rf proj/.git
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    grep -q "^workspace create --cwd ${BATS_TEST_TMPDIR}/proj --label proj " "${HERDR_STUB_DIR}/calls" || fail "$(cat "${HERDR_STUB_DIR}/calls")"
}

# --- the Reviewer's clone and the workspace lookup (tpl-047) -----------------------

@test "herdr-start: a first start creates the clone, and the Reviewer's pane starts in it" {
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(git -C "${REVIEW_CLONE}" rev-parse HEAD)" = "$(git -C proj rev-parse HEAD)" ] || fail "no clone of the project"
    [ "$(calls 'pane split' | head -1)" = "p1 --direction right --cwd ${REVIEW_CLONE} --no-focus" ] || fail "split:" "$(calls 'pane split')"
}

@test "herdr-start: a refused start creates no Reviewer clone and leaves an existing one unchanged" {
    workspace_up
    export REVIEW_CLONE="${CLONE}" REVIEWER_AGENT=shell
    run start
    assert_refused "already exists (w1)"
    [ ! -e "${CLONE}" ] || fail "created a clone"
    git clone -q proj "${CLONE}"
    local before
    before="$(git -C "${CLONE}" rev-parse origin/main)"
    (cd proj && git commit -q --allow-empty -m "later")
    run start
    assert_refused "already exists (w1)"
    [ "$(git -C "${CLONE}" rev-parse origin/main)" = "${before}" ] || fail "fetched into the clone"
    [ ! -e "${CLONE}/.claude" ] || fail "changed the clone"
}

# without_id <label>: the listed workspace with this label loses its workspace_id.
without_id() {
    local file="${HERDR_STUB_DIR}/workspaces.json"
    jq -c --arg l "$1" '.result.workspaces |= map(if .label == $l then del(.workspace_id) else . end)' "${file}" > ws.json
    mv ws.json "${file}"
}

@test "herdr-start: a workspace of the project without workspace_id stops the start" {
    workspace_up
    export REVIEW_CLONE="${CLONE}" REVIEWER_AGENT=shell
    without_id proj
    run start
    assert_refused "Could not parse 'herdr workspace list'"
    run add_worker shell
    assert_refused "Could not parse 'herdr workspace list'"
    # Nor does a second one with an ID hide it.
    workspaces proj=w1 other=w2
    jq -c '.result.workspaces += [{label: "proj"}]' "${HERDR_STUB_DIR}/workspaces.json" > ws.json
    mv ws.json "${HERDR_STUB_DIR}/workspaces.json"
    run start
    assert_refused "Could not parse 'herdr workspace list'"
}

@test "herdr-start: a workspace of another project without workspace_id doesn't stop the start" {
    workspaces other=w2
    without_id other
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(wc -l < "${HERDR_STUB_DIR}/pane-runs")" -eq 3 ]
}

# --- the credential self-test (ADR-0010, tpl-047) ----------------------------------

# credential_helper <shell code>: git's only credential helper, run for every request.
credential_helper() {
    printf '#!/usr/bin/env bash\ncat > /dev/null\necho "$1" >> "%s/helper-calls"\n%s\n' "${BATS_TEST_TMPDIR}" "$1" > bin/helper
    chmod +x bin/helper
    export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/gitconfig"
    git config --global credential.helper "${BATS_TEST_TMPDIR}/bin/helper"
}

# short_timeout <code>: a `timeout` that waits 1 second instead of the script's 20, and then exits with this
# code. Which one the real one gives for a killed command depends on its version.
short_timeout() {
    printf '#!/usr/bin/env bash\necho "$1" > "%s/timeout-arg"\nshift\n"%s" 1 "$@"\nrc=$?\n[ "${rc}" -ne 124 ] || exit %s\nexit "${rc}"\n' \
        "${BATS_TEST_TMPDIR}" "$(PATH="${PATH#*:}" command -v timeout)" "$1" > bin/timeout
    chmod +x bin/timeout
    hash -r
}

# The start stopped in the self-test: herdr was not called at all, and there is no clone.
assert_selftest_stopped() {
    [ "${status}" -ne 0 ] || fail "did not stop:" "${output}"
    assert_output_contains "$1"
    grep -qx get helper-calls || fail "the helper was not asked"
    [ ! -e "${HERDR_STUB_DIR}/calls" ] || fail "herdr was called:" "$(cat "${HERDR_STUB_DIR}/calls")"
    [ ! -e "${REVIEW_CLONE}" ] || fail "created the Reviewer's clone"
}

@test "self-test: a helper that returns a password stops the start and never shows it" {
    # shellcheck disable=SC2016 # expanded in the helper
    credential_helper '[ "$1" != get ] || printf "username=someone\npassword=hunter2\n"'
    run start
    assert_selftest_stopped "git can still obtain a GitHub credential"
    assert_output_lacks hunter2
    run add_worker shell
    assert_selftest_stopped "git can still obtain a GitHub credential"
    assert_output_lacks hunter2
}

@test "self-test: a helper that hangs stops the start (timeout's exit codes 124 and 137)" {
    credential_helper 'exec sleep 30'
    short_timeout 124
    local before="${SECONDS}"
    run start
    assert_selftest_stopped "Self-test inconclusive"
    [ "$(cat timeout-arg)" = 20 ] || fail "the script's limit is $(cat timeout-arg)"
    short_timeout 137
    run start
    assert_selftest_stopped "Self-test inconclusive"
    [ $(( SECONDS - before )) -lt 15 ] || fail "waited $(( SECONDS - before )) s"
}

@test "self-test: a legitimate GH_TOKEN alone doesn't stop the start" {
    # Like gh's helper: it answers with the token from the environment.
    # shellcheck disable=SC2016 # expanded in the helper
    credential_helper 't="${GH_TOKEN:-${GITHUB_TOKEN:-}}"; [ "$1" != get ] || [ -z "$t" ] || printf "username=x\npassword=%s\n" "$t"'
    export GH_TOKEN=hunter2 GITHUB_TOKEN=hunter3
    run git credential fill <<<$'protocol=https\nhost=github.com\n'
    assert_output_contains "password=hunter2"   # the helper does work with the token
    rm helper-calls
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Self-test: credential forwarding blocked."
    grep -qx get helper-calls || fail "the helper was not asked"
    assert_output_lacks hunter
    [ "$(wc -l < "${HERDR_STUB_DIR}/pane-runs")" -eq 3 ]
}

# --- the commands of the review-task skill (tpl-047) -------------------------------

# skill_lines <first> [<last>]: the line of review-task with this pattern, or all up to <last>, for the task tpl-007.
skill_lines() {
    local code
    code="$(sed -n "/$1/${2:+,/$2/}p" "${REPO_ROOT}/.agents/skills/review-task/SKILL.md" | sed 's/<id>/tpl-007/g')"
    [ -n "${code}" ] || fail "review-task has no line '$1'" || return 1
    printf '%s\n' "${code}"
}

@test "review-task: the command for the task file finds a task in a subfolder of the given tree" {
    local code
    mkdir -p tree/tasks/template-repo-task/.worklogs proj/tasks
    printf -- '---\nid: "tpl-007"\ntouches: ["a"]\n---\n\n# Seven\n' > tree/tasks/template-repo-task/tpl-007-seven.md
    echo "a worklog" > tree/tasks/template-repo-task/.worklogs/tpl-007.md
    echo "another task" > tree/tasks/007-other.md
    echo "another tree" > proj/tasks/tpl-007-seven.md
    code="$(skill_lines '# task file with acceptance criteria')"
    cd proj
    TASKS="${BATS_TEST_TMPDIR}/tree/tasks" run bash -c "${code}"
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "${output}" = "$(cat ../tree/tasks/template-repo-task/tpl-007-seven.md)" ] || fail "${output}"
}

@test "review-task: the fallback recreates a missing clone with the skills link" {
    local code
    mkdir -p proj/.agents/skills/demo
    echo demo > proj/.agents/skills/demo/SKILL.md
    (cd proj && commit_all "skills")
    code="$(skill_lines '^# If the clone is missing' '^fi$')"
    [[ "${code}" == *"git clone --no-local "* ]] || fail "no --no-local:" "${code}"
    WORKER_REPO_ROOT="${PWD}/proj" run bash -c "${code}"
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(readlink "${REVIEW_CLONE}/.claude/skills")" = ../.agents/skills ] || fail "no skills link"
    [ -f "${REVIEW_CLONE}/.claude/skills/demo/SKILL.md" ]
    # An existing clone stays as it is.
    rm -r "${REVIEW_CLONE}/.claude"
    WORKER_REPO_ROOT="${PWD}/proj" run bash -c "${code}"
    [ "${status}" -eq 0 ] || fail "${output}"
    [ ! -e "${REVIEW_CLONE}/.claude" ] || fail "touched an existing clone"
}

# --- the real herdr ----------------------------------------------------------------

# The server gets a home and socket of its own: in a Herdr pane the HERDR_* variables point at the live
# server with the real agents.
real_herdr() {
    rm bin/herdr
    hash -r
    command -v herdr >/dev/null || skip "herdr not installed"
    lock_herdr_servers || return 1
    local var
    # Nor may the server pass on the peer variables of the pane that runs bats.
    for var in $(compgen -e | grep '^HERDR' || true) WORKER_PANE_ID REVIEWER_PANE_ID MONITOR_PANE_ID WORKER_REPO_ROOT; do unset "${var}"; done
    mkdir -p real/{home,config,state,runtime}
    chmod 700 real/runtime
    export HOME="${PWD}/real/home" XDG_CONFIG_HOME="${PWD}/real/config" XDG_STATE_HOME="${PWD}/real/state" XDG_RUNTIME_DIR="${PWD}/real/runtime"
    ! herdr workspace list >/dev/null 2>&1 || fail "reached a server that isn't the test's" || return 1
    REAL_HERDR=1   # teardown stops it
}

# real_server_up: start the test's server. FIRST_LIST is its first successful workspace list.
real_server_up() {
    herdr server >/dev/null 2>&1 3>&- {HERDR_LOCK_FD}>&- &
    FAKE_SERVER_PID=$!   # teardown stops it
    local _
    for _ in $(seq 1 500); do ! FIRST_LIST="$(herdr workspace list 2>/dev/null)" || break; sleep 0.01; done
    herdr workspace list >/dev/null || fail "the test's server did not start" || return 1
    printf '#!/usr/bin/env bash\necho %s\n' "${FAKE_SERVER_PID}" > bin/pgrep
    chmod +x bin/pgrep
}

# A server started by the command must not keep the lock or bats's FD 3 open.
without_test_fds() { ( exec 3>&- {HERDR_LOCK_FD}>&-; exec "$@" ); }

labels() { jq -r '[.result.workspaces[].label] | sort | join(" ")'; }

# pane <label>: the ID of the one pane with this label.
pane() { herdr pane list | jq -er --arg l "$1" '.result.panes[] | select(.label == $l) | .pane_id'; }

# A shell is no agent, so report one, as a CLI's herdr integration does.
report_reviewer() { herdr pane report-agent "$(pane reviewer)" --source bats --agent codex --state idle >/dev/null; }

# Wait until the command in the pane <label> runs: a second process below the pane's shell.
wait_for_command() {
    local id _
    id="$(pane "$1")"
    for _ in $(seq 1 50); do
        ! herdr pane process-info --pane "${id}" \
            | jq -e '.result.process_info | .shell_pid as $s | any(.foreground_processes[]; .pid != $s)' >/dev/null || return 0
        sleep 0.1
    done
    fail "nothing runs in the pane $1"
}

# The JSON paths both modes read, against the installed herdr.
@test "add-worker: works with the real herdr, on a separate server" {
    real_herdr
    real_server_up
    herdr workspace create --cwd "${PWD}" --label other --no-focus >/dev/null
    run start shell shell
    [ "${status}" -eq 0 ] || fail "${output}"
    local list worker reviewer monitor added
    worker="$(pane worker)" reviewer="$(pane reviewer)" monitor="$(pane monitor)"
    report_reviewer
    wait_for_command reviewer
    run add_worker shell
    [ "${status}" -eq 0 ] || fail "${output}"
    added="$(pane worker-2)"
    list="$(herdr pane list)"
    [ "$(jq '.result.panes | length' <<<"${list}")" -eq 5 ] || fail "${list}"
    [ "$(jq -r --arg p "${added}" '.result.panes[] | select(.pane_id == $p) | .cwd' <<<"${list}")" = "$(cd proj && pwd -P)" ] || fail "${list}"
    # shellcheck disable=SC2016 # expanded in the pane
    herdr pane run "${added}" 'echo "$WORKER_PANE_ID $REVIEWER_PANE_ID $MONITOR_PANE_ID $WORKER_REPO_ROOT $REVIEW_CLONE" > '"${PWD}/env.tmp && mv ${PWD}/env.tmp ${PWD}/env.txt" >/dev/null
    for _ in $(seq 1 50); do [ ! -f env.txt ] || break; sleep 0.1; done
    [ "$(cat env.txt)" = "${added} ${reviewer} ${monitor} $(cd proj && pwd -P) ${REVIEW_CLONE}" ] || fail "$(cat env.txt)"
    [ "${added}" != "${worker}" ]
}

@test "a stop and a restore with the real herdr, on a separate server" {
    real_herdr
    real_server_up
    herdr workspace create --cwd "${PWD}" --label other --no-focus >/dev/null
    herdr workspace create --cwd "${PWD}" --label proj --no-focus >/dev/null
    run start shell shell
    assert_output_contains "already exists"
    [ "$(herdr workspace list | labels)" = "other proj" ]

    # From another terminal: down when it returns, and only the other project comes back.
    run just --justfile proj/justfile herdr-stop
    [ "${status}" -eq 0 ] || fail "${output}"
    ! kill -0 "${FAKE_SERVER_PID}" 2>/dev/null || [ "$(ps -o stat= -p "${FAKE_SERVER_PID}")" = Z ] || fail "returned with the server up"
    real_server_up
    [ "$(labels <<<"${FIRST_LIST}")" = "other" ] || fail "${FIRST_LIST}"

    # Without herdr-stop the workspace comes back, and the server's first list already has it.
    run start shell shell
    [ "${status}" -eq 0 ] || fail "${output}"
    herdr server stop
    real_server_up
    [ "$(labels <<<"${FIRST_LIST}")" = "other proj" ] || fail "${FIRST_LIST}"
    # The human opened it with plain `herdr`, and Herdr resumed the Reviewer.
    report_reviewer
    run add_worker shell
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "was not started by 'just herdr-start'"
    # herdr-start with a server of its own replaces it.
    herdr server stop
    wait "${FAKE_SERVER_PID}" || true
    FAKE_SERVER_PID=""
    run without_test_fds bash proj/scripts/herdr-start.sh shell shell
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "restored"
    [ "$(herdr workspace list | labels)" = "other proj" ] || fail "$(herdr workspace list)"
    report_reviewer
    wait_for_command reviewer

    # From a pane of the workspace that it closes.
    herdr pane run "$(pane monitor)" "just --justfile '${PWD}/proj/justfile' herdr-stop" >/dev/null
    # This line comes after the close, which ended the pane, and after the stop.
    for _ in $(seq 1 100); do ! grep -qs '^==> .*stopped' real/config/herdr/herdr-stop.log || break; sleep 0.1; done
    grep -q '^==> .*stopped' real/config/herdr/herdr-stop.log || fail "not stopped:" "$(cat real/config/herdr/herdr-stop.log)"
    ! herdr workspace list >/dev/null 2>&1 || fail "the server is still up"
    real_server_up
    [ "$(labels <<<"${FIRST_LIST}")" = "other" ] || fail "${FIRST_LIST}"
}
