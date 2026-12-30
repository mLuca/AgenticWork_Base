#!/usr/bin/env bats
# scripts/agent-gate.sh: when `just publish` may rely on a gate run that is already recorded, and when it
# must run the gate itself (spec 0001 §4.3, tpl-076). The records come from the real `just handoff`.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load agent-pr-helper
    agent_pr_setup
    TASK_FILE=tasks/grp/t-1-one.md
}

tw() { bash "${REPO_ROOT}/scripts/task-workflow.sh" "$@"; }

# Task t-1 is implemented and claimed on its branch, ready for `just handoff`.
claimed_task() {
    git switch -q -c "${BRANCH}"
    printf 'v2\n' > src/a.txt
    task_md in-progress > "${TASK_FILE}"
    commit_all "feat: the code"
    CODE="$(git rev-parse HEAD)"
}

approve_and_complete() {
    WORKER_TREE="${R}" tw verdict t-1 approve "$1" "ok" >/dev/null 2>&1
    tw record-verdict t-1 complete 2>/dev/null
}

# A task branch after a clean first review: the gate passed at $CODE, and only task state followed.
reviewed_task() {
    claimed_task
    tw handoff t-1 1 >/dev/null 2>&1
    approve_and_complete 1
    : > "${GATE_LOG}"
    github_ready
}

record() { git rev-parse --git-path agenticwork-gate-passed; }

# The `just` recipes that ran, on one line.
recipes() { cut -d' ' -f1 "${GATE_LOG}" | paste -sd' ' -; }

# assert_publish <expected recipes> [<id>]: publish succeeds and has run exactly these recipes.
assert_publish() {
    local expected="$1"
    shift
    : > "${GATE_LOG}"
    git -C "${BARE}" update-ref -d "refs/heads/$(git branch --show-current)" # tests rewrite the branch
    run --separate-stderr pr publish "$@"
    [ "${status}" -eq 0 ] || fail "exit ${status}" "${stderr}" || return 1
    [ "$(recipes)" = "${expected}" ] || fail "expected '${expected}', ran '$(recipes)'" "${stderr}" || return 1
    [ "$(pushed "$(git branch --show-current)")" = "$(git rev-parse HEAD)" ]
}

# refute_passed <what>: asked directly, which is much faster than a publish, HEAD can't rely on the record.
refute_passed() {
    run --separate-stderr bash -euo pipefail -c '. "${REPO_ROOT}/scripts/agent-gate.sh"; agg_passed check "$@"' _ \
        "${TASK_FILE}" tasks/grp/.worklogs/t-1.md
    [ "${status}" -eq 1 ] && [ -z "${output}" ] || fail "$1: exit ${status}, '${output}'" "${stderr}"
}

# --- the gate runs ---------------------------------------------------------------

@test "gate: publish runs it without a record" {
    reviewed_task
    rm -f "$(record)"
    assert_publish check t-1
}

@test "gate: publish runs it when the record is malformed or can't be read" {
    reviewed_task
    local file bad sha tag
    file="$(record)"
    [ -f "${file}" ] || fail "just handoff left no record"
    sha="${CODE}"
    git tag -a -m x annotated "${sha}"
    tag="$(git rev-parse annotated)"
    for bad in "" "check" "${sha}" "check ${sha:0:12}" "check HEAD" "check ${sha} " " check ${sha}" "check  ${sha}" \
        "check ${sha}"$'\n'"check ${sha}" "check ${sha}"$'\n' "check ${tag}" "check ${sha}^{commit}" "check --all" \
        "check $(git rev-parse "${sha}^{tree}")" "check 0123456789012345678901234567890123456789"; do
        printf '%s\n' "${bad}" > "${file}"
        refute_passed "record '${bad}'"
    done
    assert_publish check t-1
    printf 'check %s' "${sha}" > "${file}"
    refute_passed "a record that is cut off"
    printf 'check %s\n' "${sha}" > "${file}"
    chmod 000 "${file}"
    [ -r "${file}" ] || refute_passed "an unreadable record" # root can read it
    rm -f "${file}"
    mkdir "${file}"
    : > "${GATE_LOG}"
    run --separate-stderr pr publish t-1 # can't be deleted either, so nothing may be published on it
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [ -z "$(recipes)" ] || fail "$(recipes)"
}

@test "gate: publish runs it when the record names another gate" {
    reviewed_task
    printf 'check-template %s\n' "${CODE}" > "$(record)"
    assert_publish check t-1
}

@test "gate: publish runs it when the recorded commit is no ancestor of HEAD" {
    reviewed_task
    local other
    other="$(git commit-tree -p "${CODE}~1" -m "same files, other history" "${CODE}^{tree}")"
    printf 'check %s\n' "${other}" > "$(record)"
    assert_publish check t-1
}

@test "gate: publish runs it after a failed handoff or publish that followed a pass on the same commit" {
    reviewed_task
    git commit -q --allow-empty -m "publish must run the gate" # no file differs, so the record still counts
    assert_publish validate-tasks t-1
    git reset -q --hard "${CODE}"
    STUB_GATE_RC=1 run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    git reset -q --hard ORIG_HEAD
    assert_publish check t-1

    # The same for a failed gate in publish itself.
    printf 'check-template %s\n' "${CODE}" > "$(record)"
    STUB_GATE_RC=1 run pr publish t-1
    [ "${status}" -eq 1 ]
    [ ! -e "$(record)" ]
    assert_publish check t-1
}

@test "gate: an interrupted gate leaves no record" {
    reviewed_task
    printf 'check-template %s\n' "${CODE}" > "$(record)"
    STUB_GATE_HOOK='kill -KILL "${PPID}"' run pr publish t-1
    [ "${status}" -ne 0 ]
    [ ! -e "$(record)" ]
}

@test "gate: publish runs it after just reopen, also if the task is completed again by hand" {
    reviewed_task
    tw reopen t-1 "CI is red" >/dev/null 2>&1 || true
    grep -q '^status: in-progress' "${TASK_FILE}"
    task_md completed approved > "${TASK_FILE}"
    commit_all "completed by hand"
    assert_publish check t-1
}

@test "gate: publish runs it after a change to any other file" {
    local file start
    task_md pending | sed 's/t-1/t-2/' > tasks/grp/t-2-two.md
    commit_all "second task"
    git update-ref refs/remotes/origin/main HEAD
    reviewed_task
    start="$(git rev-parse HEAD)"
    cp "$(record)" "${BATS_TEST_TMPDIR}/record"
    for file in src/new.txt justfile tasks/README.md tasks/grp/.worklogs/t-2.md tasks/grp/.worklogs/t-1.md.sh \
        tasks/.worklogs/t-1.md "src/grün.txt" $'src/new\nline.txt' src/a.txt tasks/grp/t-2-two.md; do
        git reset -q --hard "${start}"
        mkdir -p "$(dirname "${file}")"
        printf '\nmore\n' >> "${file}"
        commit_all "change"
        refute_passed "${file}"
        case "${file}" in
            src/a.txt | */t-2-two.md)
                cp "${BATS_TEST_TMPDIR}/record" "$(record)"
                assert_publish check t-1
                ;;
        esac
    done
    git reset -q --hard "${start}"
    cp "${BATS_TEST_TMPDIR}/record" "$(record)"
    git rm -q src/a.txt && git commit -q -m "delete"
    refute_passed "a deleted file"
    git reset -q --hard "${start}"
    git mv -f src/a.txt tasks/grp/.worklogs/t-1.md && git commit -q -m "rename" # only the old name tells
    refute_passed "a file renamed to the worklog"
}

@test "gate: publish runs it after the task file moved" {
    reviewed_task
    git mv "${TASK_FILE}" tasks/t-1-one.md
    git commit -q -m "move"
    assert_publish check t-1
}

@test "gate: publish runs it after a submodule moved, whatever .gitmodules ignores" {
    git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),sub"
    printf '[submodule "sub"]\n\tpath = sub\n\turl = ./sub\n\tignore = all\n' > .gitmodules
    git add .gitmodules && git commit -q -m "submodule"
    git update-ref refs/remotes/origin/main HEAD
    mkdir sub
    reviewed_task
    git update-index --cacheinfo "160000,${CODE},sub"
    git commit -q -m "bump the submodule"
    assert_publish check t-1
}

@test "gate: publish runs it after a merge of main, an empty one as well" {
    reviewed_task
    git switch -q main
    git commit -q --allow-empty -m "main moves on"
    git update-ref refs/remotes/origin/main HEAD
    git switch -q "${BRANCH}"
    git merge -q --no-edit main
    [ "$(git rev-parse 'HEAD^{tree}')" = "$(git rev-parse 'HEAD~1^{tree}')" ] || fail "the merge is not empty"
    assert_publish check t-1
}

@test "gate: the first publish of a plan or fix branch runs it, and so does every new commit" {
    reviewed_task # leaves a record in this checkout
    for b in plan/p fix/f; do
        git switch -q -c "${b}" main
        change "src/${b#*/}.txt"
        assert_publish check
        change tasks/README.md
        assert_publish check
        git commit -q --allow-empty -m "empty"
        assert_publish check
    done
}

@test "gate: on a fix branch with a task id, only a pass of HEAD itself counts" {
    git switch -q -c fix/f
    change src/b.txt
    github_ready
    assert_publish check t-1
    printf '\nmore\n' >> "${TASK_FILE}"
    commit_all "task file"
    assert_publish check t-1
    assert_publish validate-tasks t-1
}

# --- the gate is skipped ---------------------------------------------------------

@test "gate: after a clean review publish validates the tasks and names the commit that passed" {
    reviewed_task
    assert_publish validate-tasks t-1
    [[ "${stderr}" == *"just check"*"passed at ${CODE}"* ]] || fail "${stderr}"
    [ "${output}" = "[PR:OPENED] task=t-1 branch=${BRANCH} pr=${URL}" ] || fail "${output}"
}

@test "gate: works in a linked worktree, whose record is its own" {
    git worktree add -q "${BATS_TEST_TMPDIR}/linked" -b "${BRANCH}"
    printf 'GH_TOKEN=tok-pr\n' > .env
    cd "${BATS_TEST_TMPDIR}/linked"
    R="${PWD}"
    git switch -q --detach
    git branch -q -D "${BRANCH}"
    claimed_task
    tw handoff t-1 1 >/dev/null 2>&1
    approve_and_complete 1
    github_ready
    [ -f "$(record)" ]
    [ ! -e "${BATS_TEST_TMPDIR}/repo/.git/agenticwork-gate-passed" ]
    assert_publish validate-tasks t-1
}

@test "gate: invalid tasks stop publish before the push, also if the gate is skipped" {
    reviewed_task
    STUB_VALIDATE_RC=1 run --separate-stderr pr publish t-1
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"just validate-tasks failed"* ]] || fail "${stderr}"
    [ "$(recipes)" = validate-tasks ]
    assert_nothing_published
}

@test "gate: a publish that failed after the gate doesn't repeat it, on every kind of branch" {
    local b id
    completed_task
    for b in "${BRANCH}" plan/p fix/f; do
        id=t-1
        if [ "${b}" != "${BRANCH}" ]; then
            id=""
            git switch -q -c "${b}" main
            change "src/${b#*/}.txt"
        fi
        for failure in push pr; do
            rm -f "$(record)"
            stub_gh_reset
            rm -f "${STUB_GIT_REJECT}"
            : > "${GATE_LOG}"
            [ "${failure}" = push ] || stub_gh_respond --once --rc 1 --stderr "HTTP 502" 'pr create *'
            github_ready
            [ "${failure}" = pr ] || stub_git_push_reject 'remote: Internal Server Error'
            run pr publish ${id:+"${id}"}
            [ "${status}" -ne 0 ] || fail "${b}: the ${failure} did not fail"
            [ "$(recipes)" = check ] || fail "${b}: $(recipes)" "${output}"
            rm -f "${STUB_GIT_REJECT}"
            assert_publish validate-tasks ${id:+"${id}"}
        done
    done
}

# --- what changes while the gate runs --------------------------------------------

@test "gate: publish stops without a record when HEAD moves while the gate runs" {
    completed_task
    github_ready
    STUB_GATE_HOOK='git commit -q --allow-empty -m "in between"' run --separate-stderr pr publish t-1
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [[ "${stderr}" == *"HEAD moved"* ]] || fail "${stderr}"
    [ ! -e "$(record)" ]
    assert_nothing_published
}

@test "gate: publish stops without a record when a file changes while the gate runs" {
    local hook
    completed_task
    github_ready
    for hook in 'echo x >> src/a.txt' 'echo x > src/new.txt' 'echo x >> tasks/grp/t-1-one.md'; do
        STUB_GATE_HOOK="${hook}" run --separate-stderr pr publish t-1
        [ "${status}" -eq 1 ] || fail "${hook}: exit ${status}" "${stderr}"
        [[ "${stderr}" == *"changed while the gate ran"* ]] || fail "${stderr}"
        [ ! -e "$(record)" ]
        git reset -q --hard && git clean -qfd
    done
    assert_nothing_published
}

@test "gate: publish doesn't push a commit made while it validates the tasks" {
    reviewed_task
    sed -i 's/^\[ "$1" != validate-tasks \].*/[ "$1" != validate-tasks ] || { git commit -q --allow-empty -m between; exit 0; }/' "${STUB_GH_DIR}/bin/just"
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [[ "${stderr}" == *"HEAD moved"* ]] || fail "${stderr}"
    assert_nothing_published
}

@test "gate: handoff changes nothing and leaves no record when HEAD or the code changes while the gate runs" {
    local hook
    claimed_task
    for hook in 'git commit -q --allow-empty -m "in between"' 'echo x >> src/a.txt' 'echo x > src/new.txt' 'git switch -q -c task/other'; do
        STUB_GATE_HOOK="${hook}" run --separate-stderr tw handoff t-1 1
        [ "${status}" -eq 1 ] || fail "${hook}: exit ${status}" "${stderr}"
        [ -z "${output}" ] || fail "${hook}: ${output}"
        [ ! -e "$(record)" ] || fail "${hook}: record"
        grep -q '^status: in-progress' "${TASK_FILE}"
        [ ! -e tasks/grp/.worklogs/t-1.md ]
        git switch -q "${BRANCH}" 2>/dev/null
        git reset -q --hard "${CODE}" && git clean -qfd
    done
}

@test "gate: handoff records no pass when another task file was uncommitted during the gate" {
    task_md pending | sed 's/t-1/t-2/' > tasks/grp/t-2-two.md
    commit_all "second task"
    git update-ref refs/remotes/origin/main HEAD
    claimed_task
    printf '\nnote\n' >> tasks/grp/t-2-two.md
    # Reverted while the gate runs: HEAD alone was never tested.
    STUB_GATE_HOOK='git checkout -q -- tasks/grp/t-2-two.md' run tw handoff t-1 1
    [ "${status}" -eq 0 ] || fail "${output}"
    [ ! -e "$(record)" ]
    approve_and_complete 1
    github_ready
    assert_publish check t-1
}
