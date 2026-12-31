#!/usr/bin/env bats
# scripts/agent-config.sh: reader and validator of .agenticwork.json (spec 0003 §4.1, §4.2; ADR-0014).
# `get` reads the file from main as last synced, `validate` the working tree's file.

setup() {
    load test_helper
    CONFIG="${REPO_ROOT}/scripts/agent-config.sh"
    REPO="${BATS_TEST_TMPDIR}/repo"
    git_init "${REPO}"
    cd "${REPO}" || return 1
    git commit -q --allow-empty -m "root"
}

get() { bash "${CONFIG}" get "$@"; }
validate() { bash "${CONFIG}" validate "$@"; }

# Commit <json> as .agenticwork.json on the current branch.
commit_config() {
    printf '%s\n' "$1" > .agenticwork.json
    commit_all "config"
}

# assert_get <key> <expected output>
assert_get() {
    run get "$1"
    [ "${status}" -eq 0 ] || fail "get $1 exited ${status}: ${output}"
    [ "${output}" = "$2" ] || fail "get $1: expected '$2', got '${output}'"
}

assert_defaults() {
    assert_get version 1
    assert_get agents.worker claude
    assert_get agents.reviewer codex
    assert_get pr.max_open 2
    assert_get pr.ready_on_green true
    assert_get pr.ci_timeout_minutes 50
    assert_get pr.gate_paths ""
    assert_get verify.timeout_seconds 600
    assert_get github.tier 2
    assert_get github.merge_gate human
    assert_get captain.allowed false
}

# assert_rejected <json> <text>: both commands exit 1 for the config, and the message contains the text.
assert_rejected() {
    commit_config "$1"
    local cmd
    for cmd in "validate" "get pr.max_open"; do
        # shellcheck disable=SC2086 # a command and its argument
        run ${cmd}
        [ "${status}" -eq 1 ] || fail "'${cmd}' exited ${status} for: $1" "${output}"
        assert_output_contains "$2"
    done
}

assert_accepted() {
    printf '%s\n' "$1" > .agenticwork.json
    run validate
    [ "${status}" -eq 0 ] || fail "rejected: $1" "${output}"
}

# --- defaults and values ---------------------------------------------------------

@test "a missing file gives the built-in defaults" {
    assert_defaults
}

@test "missing keys and empty sections give the built-in defaults" {
    commit_config '{}'
    assert_defaults
    commit_config '{"version": 1, "agents": {}, "pr": {}, "verify": {}, "github": {}, "captain": {}}'
    assert_defaults
}

@test "a repository without any main branch gives the built-in defaults" {
    git branch -m trunk
    assert_defaults
}

@test "returns the configured values, false included" {
    commit_config '{"version": 1,
        "agents": {"worker": "agy", "reviewer": "shell"},
        "pr": {"max_open": 5, "ready_on_green": false, "ci_timeout_minutes": 9999, "gate_paths": ["pyproject.toml", "my dir/x"]},
        "verify": {"timeout_seconds": 86400}}'
    assert_get agents.worker agy
    assert_get agents.reviewer shell
    assert_get pr.max_open 5
    assert_get pr.ready_on_green false
    assert_get pr.ci_timeout_minutes 9999
    assert_get pr.gate_paths $'pyproject.toml\nmy dir/x'
    assert_get verify.timeout_seconds 86400
}

@test "prints integers plainly however they are written" {
    commit_config '{"pr": {"max_open": 3.0, "ci_timeout_minutes": 5e1}}'
    assert_get pr.max_open 3
    assert_get pr.ci_timeout_minutes 50
}

@test "a trailing slash in gate_paths is accepted and dropped" {
    commit_config '{"pr": {"gate_paths": ["base-image/", "a/b/"]}}'
    assert_get pr.gate_paths $'base-image\na/b'
}

@test "get refuses a key that does not exist, a section and a missing argument" {
    local key
    for key in pr.max_opn pr github github.merge_gates ""; do
        run get "${key}"
        [ "${status}" -eq 1 ] || fail "get '${key}' exited ${status}"
        assert_output_contains "unknown configuration key '${key}'"
    done
    run get
    [ "${status}" -eq 1 ]
    assert_output_contains "usage"
}

# --- schema ----------------------------------------------------------------------

@test "rejects unknown keys and names them" {
    assert_rejected '{"max_open": 2}' '"max_open"'
    assert_rejected '{"pr": {"max_opn": 2}}' '"pr.max_opn"'
    assert_rejected '{"agents": {"monitor": "shell"}}' '"agents.monitor"'
    # A dotted name at the top level is not the nested key.
    assert_rejected '{"pr.max_open": 2}' '"pr.max_open": unknown key'
}

@test "github.merge_gate is approval or human and nothing else, agent included until just merge exists (spec 0003 §4.7)" {
    local value
    for value in approval human; do
        assert_accepted "{\"github\": {\"merge_gate\": \"${value}\"}}"
        commit_config "{\"github\": {\"merge_gate\": \"${value}\"}}"
        assert_get github.merge_gate "${value}"
        assert_get github.tier 2
    done
    for value in '"agent"' '"Approval"' '"human "' '""' true 1 null '["approval"]'; do
        assert_rejected "{\"github\": {\"merge_gate\": ${value}}}" '"github.merge_gate": must be one of approval, human, not '
    done
}

@test "github.tier is 0, 1 or 2 and nothing else" {
    local value
    for value in 0 1 2; do
        assert_accepted "{\"github\": {\"tier\": ${value}}}"
        commit_config "{\"github\": {\"tier\": ${value}}}"
        assert_get github.tier "${value}"
    done
    for value in -1 3 1.5 '"2"' true null '[]'; do
        assert_rejected "{\"github\": {\"tier\": ${value}}}" '"github.tier": must be an integer from 0 to 2'
    done
}

@test "captain.allowed is true or false and nothing else (spec 0004 §4.2)" {
    local value
    commit_config '{"captain": {"allowed": false}}'
    assert_get captain.allowed false
    for value in '"true"' 1 null '[]' '{}'; do
        assert_rejected "{\"captain\": {\"allowed\": ${value}}, \"github\": {\"merge_gate\": \"approval\"}}" \
            '"captain.allowed": must be true or false, not '
    done
    assert_rejected '{"captain": true}' '"captain": must be an object'
    assert_rejected '{"captain": {"alowed": true}}' '"captain.alowed": unknown key'
}

@test "captain.allowed can be true only with the approval gate; get refuses every key otherwise" {
    local config key pair='"captain.allowed": can be true only if "github.merge_gate" is "approval"'
    for config in '{"captain": {"allowed": true}}' \
        '{"captain": {"allowed": true}, "github": {}}' \
        '{"captain": {"allowed": true}, "github": {"tier": 2}}' \
        '{"captain": {"allowed": true}, "github": {"merge_gate": "human"}}'; do
        assert_rejected "${config}" "${pair}"
        for key in captain.allowed github.merge_gate agents.worker; do
            run get "${key}"
            [ "${status}" -eq 1 ] || fail "get ${key} exited ${status} for: ${config}" "${output}"
            assert_output_contains "${pair}"
            [ -z "$(bash "${CONFIG}" get "${key}" 2>/dev/null)" ] || fail "get ${key} printed a value for: ${config}"
        done
    done
    config='{"captain": {"allowed": true}, "github": {"merge_gate": "approval"}}'
    assert_accepted "${config}"
    commit_config "${config}"
    assert_get captain.allowed true
    assert_get github.merge_gate approval
    for config in '{"captain": {"allowed": false}, "github": {"merge_gate": "human"}}' '{"github": {"merge_gate": "human"}}'; do
        assert_accepted "${config}"
        commit_config "${config}"
        assert_get captain.allowed false
    done
}

@test "the rule across captain.allowed and github.merge_gate is silent while either is invalid by itself" {
    local config
    # Each of these has exactly one problem, so exactly one line.
    for config in '{"captain": {"allowed": "true"}}' \
        '{"captain": {"allowed": null}, "github": {"merge_gate": "human"}}' \
        '{"captain": true}' \
        '{"captain": {"allowed": true}, "github": {"merge_gate": "agent"}}' \
        '{"captain": {"allowed": true}, "github": {"merge_gate": null}}' \
        '{"captain": {"allowed": true}, "github": {"merge_gate": ["approval"]}}' \
        '{"captain": {"allowed": true}, "github": "approval"}' \
        '{"captain": {"allowed": true}, "github": null}' \
        '[{"captain": {"allowed": true}}]' 'null' '"x"'; do
        assert_rejected "${config}" 'ERROR: '
        run validate
        [ "${#lines[@]}" -eq 1 ] || fail "more than one problem for: ${config}" "${output}"
        assert_output_contains ' must be '
        assert_output_lacks "can be true only if"
        assert_output_lacks "jq:"
    done
    # A problem elsewhere doesn't hide it.
    printf '{"captain": {"allowed": true}, "pr": {"max_open": 9}}\n' > .agenticwork.json
    run validate
    [ "${#lines[@]}" -eq 2 ] || fail "${output}"
    assert_output_contains '"pr.max_open"'
    assert_output_contains '"captain.allowed": can be true only if'
}

@test "rejects wrong types and names the key" {
    assert_rejected '[]' "top level"
    assert_rejected '{"version": "1"}' '"version"'
    assert_rejected '{"agents": "claude"}' '"agents"'
    assert_rejected '{"agents": {"worker": ["claude"]}}' '"agents.worker"'
    assert_rejected '{"pr": null}' '"pr"'
    assert_rejected '{"pr": {"max_open": "2"}}' '"pr.max_open"'
    assert_rejected '{"pr": {"max_open": null}}' '"pr.max_open"'
    assert_rejected '{"pr": {"ready_on_green": "false"}}' '"pr.ready_on_green"'
    assert_rejected '{"pr": {"gate_paths": "scripts"}}' '"pr.gate_paths"'
    assert_rejected '{"pr": {"gate_paths": [1]}}' '"pr.gate_paths"'
    assert_rejected '{"verify": {"timeout_seconds": true}}' '"verify.timeout_seconds"'
}

@test "rejects values out of range and accepts the limits" {
    assert_rejected '{"version": 2}' '"version"'
    assert_rejected '{"agents": {"worker": "gemini"}}' '"agents.worker"'
    assert_rejected '{"agents": {"reviewer": ""}}' '"agents.reviewer"'
    assert_rejected '{"pr": {"max_open": 0}}' '"pr.max_open"'
    assert_rejected '{"pr": {"max_open": 6}}' '"pr.max_open"'
    assert_rejected '{"pr": {"max_open": 1.5}}' '"pr.max_open"'
    assert_rejected '{"pr": {"ci_timeout_minutes": 0}}' '"pr.ci_timeout_minutes"'
    assert_rejected '{"pr": {"ci_timeout_minutes": 10000}}' '"pr.ci_timeout_minutes"'
    assert_rejected '{"verify": {"timeout_seconds": 0}}' '"verify.timeout_seconds"'
    assert_rejected '{"verify": {"timeout_seconds": 86401}}' '"verify.timeout_seconds"'
    assert_accepted '{"pr": {"max_open": 1, "ci_timeout_minutes": 1}, "verify": {"timeout_seconds": 1}}'
    assert_accepted '{"pr": {"max_open": 5, "ci_timeout_minutes": 9999}, "verify": {"timeout_seconds": 86400}}'
}

@test "rejects gate_paths that are empty, absolute, or have an empty, . or .. segment" {
    local path
    for path in "" "." ".." "/" "/x" "./x" "./" "a/./b" "a/." "a/../b" "../x" "a/.." "a//b" "a//"; do
        assert_rejected "{\"pr\": {\"gate_paths\": [\"ok\", \"${path}\"]}}" "\"pr.gate_paths\": invalid path \"${path}\""
    done
    assert_accepted '{"pr": {"gate_paths": [".github", "..x", "a.b/c..d", "...", ".eslintrc.json"]}}'
}

@test "rejects control characters in gate_paths, because get prints one path per line" {
    assert_rejected '{"pr": {"gate_paths": ["a\n.."]}}' '"pr.gate_paths": invalid path "a\n.."'
}

@test "reports every problem, not only the first" {
    printf '{"pr": {"max_open": 9, "max_opn": 1}, "github": {"merge_gate": "agent"}}\n' > .agenticwork.json
    run validate
    [ "${status}" -eq 1 ]
    assert_output_contains '"pr.max_open"'
    assert_output_contains '"pr.max_opn"'
    assert_output_contains '"github.merge_gate"'
}

@test "rejects invalid JSON, comments, an empty file and more than one value" {
    assert_rejected '{oops}' "not valid JSON"
    assert_rejected '{"version": 1} // comment' "not valid JSON"
    assert_rejected '{"pr": {"max_open": 2,}}' "not valid JSON"
    assert_rejected '' "exactly one JSON object"
    assert_rejected '{} {}' "exactly one JSON object"
}

@test "the same CLI as Worker and Reviewer is a warning, not an error" {
    printf '{"agents": {"worker": "codex", "reviewer": "codex"}}\n' > .agenticwork.json
    run validate
    [ "${status}" -eq 0 ]
    assert_output_contains "WARNING"
    # The default of the missing key counts too.
    printf '{"agents": {"reviewer": "claude"}}\n' > .agenticwork.json
    run validate
    [ "${status}" -eq 0 ]
    assert_output_contains "WARNING"
    printf '{"agents": {"worker": "codex", "reviewer": "claude"}}\n' > .agenticwork.json
    run validate
    [ "${status}" -eq 0 ]
    assert_output_lacks "WARNING"
}

# --- which copy counts -----------------------------------------------------------

@test "validate passes without a file and fails for a named file that is missing" {
    run validate
    [ "${status}" -eq 0 ]
    run validate missing.json
    [ "${status}" -eq 1 ]
    assert_output_contains "missing.json"
}

@test "validate checks a named file instead of the repository's" {
    printf '{"nope": 1}\n' > .agenticwork.json
    printf '{"pr": {"max_open": 3}}\n' > other.json
    run validate other.json
    [ "${status}" -eq 0 ]
    printf '{"pr": {"max_open": 7}}\n' > other.json
    run validate other.json
    [ "${status}" -eq 1 ]
    assert_output_contains "other.json"
}

@test "validate finds the repository's file from a subdirectory" {
    printf '{"nope": 1}\n' > .agenticwork.json
    mkdir -p sub/dir && cd sub/dir
    run validate
    [ "${status}" -eq 1 ]
    assert_output_contains '"nope"'
}

@test "validate refuses a symlink, which get could not follow in a commit" {
    printf '{}\n' > real.json
    ln -s real.json .agenticwork.json
    run validate
    [ "${status}" -eq 1 ]
    assert_output_contains "regular file"
    ln -sfn gone.json .agenticwork.json
    run validate
    [ "${status}" -eq 1 ]
}

@test "get ignores the working tree and the current branch; validate sees the working tree" {
    commit_config '{"pr": {"max_open": 3}}'
    git switch -q -c task/x
    commit_config '{"pr": {"max_open": 4}}'
    assert_get pr.max_open 3
    printf '{"pr": {"max_open": 99}}\n' > .agenticwork.json
    assert_get pr.max_open 3
    run validate
    [ "${status}" -eq 1 ]
    assert_output_contains '"pr.max_open"'
}

@test "get prefers origin/main over local main, also when only local main has the file" {
    git update-ref refs/remotes/origin/main HEAD
    commit_config '{"pr": {"max_open": 4}}'
    assert_get pr.max_open 2
    git update-ref refs/remotes/origin/main HEAD
    commit_config '{"pr": {"max_open": 5}}'
    assert_get pr.max_open 4
}

@test "get works from a subdirectory and from a linked worktree" {
    commit_config '{"pr": {"max_open": 3}}'
    git worktree add -q -b task/y "${BATS_TEST_TMPDIR}/wt"
    mkdir -p sub/dir "${BATS_TEST_TMPDIR}/wt/sub"
    cd sub/dir
    assert_get pr.max_open 3
    cd "${BATS_TEST_TMPDIR}/wt/sub"
    assert_get pr.max_open 3
}

@test "get names the copy on main when it is invalid" {
    commit_config '{"pr": {"max_open": 0}}'
    git update-ref refs/remotes/origin/main HEAD
    run get agents.worker
    [ "${status}" -eq 1 ]
    assert_output_contains "refs/remotes/origin/main:.agenticwork.json"
    [ -z "$(bash "${CONFIG}" get agents.worker 2>/dev/null)" ]
}

@test "get and validate fail outside a git checkout" {
    mkdir "${BATS_TEST_TMPDIR}/plain" && cd "${BATS_TEST_TMPDIR}/plain"
    run env GIT_CEILING_DIRECTORIES="${BATS_TEST_TMPDIR}" bash "${CONFIG}" get pr.max_open
    [ "${status}" -eq 1 ]
    assert_output_contains "git checkout"
    run env GIT_CEILING_DIRECTORIES="${BATS_TEST_TMPDIR}" bash "${CONFIG}" validate
    [ "${status}" -eq 1 ]
    assert_output_contains "git checkout"
}

# --- library, tools and the gate -------------------------------------------------

@test "sourcing the library runs nothing and gives agc_get, also under set -euo pipefail" {
    commit_config '{"pr": {"max_open": 3}}'
    # shellcheck disable=SC2016 # expanded by the inner bash
    run bash -c 'set -euo pipefail; . "$1"; n="$(agc_get pr.max_open)"; echo "n=${n}"; agc_get nope || echo "rc=$?"' _ "${CONFIG}"
    [ "${status}" -eq 0 ]
    [ "${lines[0]}" = "n=3" ]
    assert_output_contains "rc=1"
}

@test "without jq both commands exit 1 and say so" {
    local bin="${BATS_TEST_TMPDIR}/bin" tool
    mkdir "${bin}"
    for tool in bash git; do ln -s "$(command -v "${tool}")" "${bin}/${tool}"; done
    for tool in "get pr.max_open" "validate"; do
        # shellcheck disable=SC2086 # a command and its argument
        run env PATH="${bin}" bash "${CONFIG}" ${tool}
        [ "${status}" -eq 1 ] || fail "'${tool}' exited ${status}" "${output}"
        assert_output_contains "jq"
        assert_output_contains "PATH"
    done
}

@test "an unknown command and extra arguments are usage errors" {
    local args
    for args in "" "nope" "get a b" "validate a b"; do
        # shellcheck disable=SC2086 # split on purpose
        run bash "${CONFIG}" ${args}
        [ "${status}" -eq 1 ] || fail "'${args}' exited ${status}"
        assert_output_contains "usage"
    done
}

@test "just validate-json and just check fail on an invalid .agenticwork.json" {
    mkdir scripts tasks
    cp "${REPO_ROOT}/justfile" .
    cp "${REPO_ROOT}/scripts/validate-jsonc.js" "${CONFIG}" scripts/
    commit_config '{"version": 1}'
    run just validate-json
    [ "${status}" -eq 0 ] || fail "${output}"
    run just check
    assert_output_contains "fmt-check is not configured yet"

    commit_config '{"pr": {"max_open": 0}}'
    run just validate-json
    [ "${status}" -ne 0 ]
    assert_output_contains '"pr.max_open"'
    run just check
    [ "${status}" -ne 0 ]
    assert_output_contains '"pr.max_open"'
    assert_output_lacks "fmt-check"
}

@test "just verify: the configured timeout is the default, an argument wins, an invalid config stops it" {
    mkdir scripts bin
    cp "${REPO_ROOT}/justfile" .
    cp "${CONFIG}" scripts/
    # shellcheck disable=SC2016 # expanded by the stub
    printf '#!/usr/bin/env bash\necho "taskmd[$#]: $*"\n' > bin/taskmd
    chmod +x bin/taskmd
    export PATH="${REPO}/bin:${PATH}"
    verify() { just verify "$@" 2>/dev/null; }

    run verify t-1
    [ "${output}" = "taskmd[4]: verify t-1 --timeout 600" ] || fail "without a config: ${output}"
    commit_config '{"verify": {"timeout_seconds": 45}}'
    run verify t-1
    [ "${output}" = "taskmd[4]: verify t-1 --timeout 45" ] || fail "configured: ${output}"
    run verify t-1 30
    [ "${output}" = "taskmd[4]: verify t-1 --timeout 30" ] || fail "argument: ${output}"

    commit_config '{"verify": {"timeout_seconds": 0}}'
    run just verify t-1
    [ "${status}" -ne 0 ]
    assert_output_contains '"verify.timeout_seconds"'
    assert_output_lacks "taskmd["
}

# --- settings for a newer reader (tpl-075) ----------------------------------------

# main has the scripts, then a merge adds pr.new_key with a reader that knows it. origin/main is that merge;
# local main, checked out here, is still at the version before it.
older_checkout() {
    mkdir scripts
    cp "${REPO_ROOT}/justfile" .
    cp "${CONFIG}" scripts/
    commit_all "scripts"
    old="$(git rev-parse HEAD)"
    teach_reader scripts/agent-config.sh
    commit_config "${1:-{\"pr\": {\"new_key\": true\}\}}"
    git update-ref refs/remotes/origin/main HEAD
    git reset -q --hard "${old}"
}

@test "newer settings: get stays strict and names the cause and the way out" {
    older_checkout
    run bash scripts/agent-config.sh get pr.max_open
    [ "${status}" -eq 1 ] || fail "${output}"
    [ "${lines[0]}" = 'ERROR: refs/remotes/origin/main:.agenticwork.json: "pr.new_key": unknown key' ] || fail "${output}"
    assert_output_contains "==> Cause: "
    [ "$(way_out)" = "cd ${PWD} && just sync-main" ] || fail "${output}"
    [ -z "$(bash scripts/agent-config.sh get pr.max_open 2>/dev/null)" ]
    # Elsewhere: the copy of the main checkout, with the same arguments.
    git worktree add -q -b task/y "${BATS_TEST_TMPDIR}/wt"
    cd "${BATS_TEST_TMPDIR}/wt"
    run bash scripts/agent-config.sh get pr.max_open
    [ "$(way_out)" = "(cd ${REPO} && just sync-main)"$'\n'"bash ${REPO}/scripts/agent-config.sh get pr.max_open" ] || fail "${output}"
}

@test "newer settings: no hint while the reader on main is this one, is missing, or the version is unknown" {
    older_checkout
    git merge -q --ff-only refs/remotes/origin/main
    commit_config '{"pr": {"typo": 1}}'
    git update-ref refs/remotes/origin/main HEAD
    error='ERROR: refs/remotes/origin/main:.agenticwork.json: "pr.typo": unknown key'
    run bash scripts/agent-config.sh get pr.max_open
    [ "${status}" -eq 1 ]
    [ "${output}" = "${error}" ] || fail "${output}"
    run bash -c '. "$1"; _AGC_VERSION=""; agc_get pr.max_open' _ "${CONFIG}"
    [ "${output}" = "${error}" ] || fail "${output}"
    git rm -q scripts/agent-config.sh
    commit_all "no reader"
    git update-ref refs/remotes/origin/main HEAD
    run get pr.max_open
    [ "${output}" = "${error}" ] || fail "${output}"
}

@test "newer settings: the version is the one that was loaded, also after a sync replaced the file" {
    older_checkout
    run bash -c 'cd scripts && . ./agent-config.sh && cd .. && git merge -q --ff-only refs/remotes/origin/main && agc_get pr.max_open'
    [ "${status}" -eq 1 ] || fail "${output}"
    assert_output_contains "==> Way out: "
}

@test "newer settings: just verify on an older branch takes an explicit limit, as its way out says" {
    older_checkout
    mkdir bin
    printf '#!/usr/bin/env bash\necho "taskmd[$#]: $*"\n' > bin/taskmd
    chmod +x bin/taskmd
    export PATH="${REPO}/bin:${PATH}"
    git worktree add -q -b task/y "${BATS_TEST_TMPDIR}/wt"
    cd "${BATS_TEST_TMPDIR}/wt"
    run just verify t-1
    [ "${status}" -ne 0 ]
    assert_output_contains '"pr.new_key": unknown key'
    assert_output_lacks "taskmd["
    command="$(way_out)"
    [ "${command}" = "just verify <id> <seconds>" ] || fail "${output}"
    command="${command/<id>/t-1}"
    run bash -c "${command/<seconds>/30}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "taskmd[4]: verify t-1 --timeout 30"
    # In the main checkout syncing is enough.
    cd "${REPO}"
    run just verify t-1
    [ "$(way_out)" = "cd ${REPO} && just sync-main" ] || fail "${output}"
}

@test "the repository's own file is valid and holds today's values" {
    run validate "${REPO_ROOT}/.agenticwork.json"
    [ "${status}" -eq 0 ] || fail "${output}"
    commit_config "$(cat "${REPO_ROOT}/.agenticwork.json")"
    assert_get agents.worker claude
    assert_get agents.reviewer agy
    assert_get pr.max_open 2
    assert_get pr.ready_on_green true
    assert_get pr.ci_timeout_minutes 50
    assert_get pr.gate_paths base-image
    assert_get verify.timeout_seconds 600
    assert_get github.tier 2
    assert_get github.merge_gate approval
    assert_get captain.allowed true
}
