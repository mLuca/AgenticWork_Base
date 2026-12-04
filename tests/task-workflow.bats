#!/usr/bin/env bats
# scripts/task-workflow.sh: ADR-0006 lifecycle helpers (handoff, verdict, record-verdict,
# check-approvals, active). Uses the real `taskmd`; only the verification gate (`just`) is stubbed.

setup() {
    load test_helper
    command -v taskmd >/dev/null || skip "taskmd not installed"
    STUBS="${BATS_TEST_TMPDIR}/stubs"
    mkdir -p "${STUBS}"
    # Gate stub: records its arguments, exits with $STUB_GATE_RC (default 0).
    # shellcheck disable=SC2016 # expanded by the stub at run time
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/gate.log"\nexit "${STUB_GATE_RC:-0}"\n' "${BATS_TEST_TMPDIR}" > "${STUBS}/just"
    chmod +x "${STUBS}/just"
    export PATH="${STUBS}:${PATH}"
    unset WORKER_TREE WORKER_REPO_ROOT HERDR_PANE_ID

    W="${BATS_TEST_TMPDIR}/worker"
    git_init "${W}"
    cd "${W}" || return 1
    W="$(git rev-parse --show-toplevel)"   # canonical path, as the script reports it
    printf 'dir: ./tasks\nworklogs: true\n' > .taskmd.yaml   # taskmd refuses worklog writes without it
    touch .agentic-template
    mkdir -p tasks/grp src
    task_md t-1 pending '"x"' > tasks/grp/t-1-one.md
    printf 'readme\n' > tasks/README.md
    printf 'code\n' > src/a.txt
    commit_all "init"
}

tw() {
    bash "${REPO_ROOT}/scripts/task-workflow.sh" "$@"
}

# task_md <id> <status> <inline tags> -> a minimal taskmd task file on stdout
task_md() {
    printf -- '---\nid: "%s"\ntitle: "T %s"\nstatus: %s\npriority: high\ndependencies: []\ntouches: []\ntags: [%s]\n---\n\n# Task %s\n' \
        "$1" "$1" "$2" "$3" "$1"
}

# fm <file> <key> -> raw frontmatter value
fm() {
    awk -v k="$2" 'NR > 1 && /^---/ {exit} index($0, k ":") == 1 {sub("^" k ":[ \t]*", ""); print; exit}' "$1"
}

T1=tasks/grp/t-1-one.md
WL1=tasks/grp/.worklogs/t-1.md

# Worker side: task branch with t-1 claimed and committed.
claim() {
    git switch -q -c "${1:-task/t-1-one}"
    sed -i 's/^status: .*/status: in-progress/' "${T1}"
    commit_all "claim"
}

# A Reviewer clone of the Worker repo (the Reviewer never works inside the Worker's tree).
REV=""
review_clone() {
    REV="${BATS_TEST_TMPDIR}/review"
    [ -d "${REV}" ] || git clone -q "${W}" "${REV}"
}

verdict() {
    review_clone
    (cd "${REV}" && WORKER_TREE="${W}" tw verdict "$@")
}

# Drive t-1 through rounds 1..N-1 with `changes` verdicts, then hand off round N.
advance_to_round() {
    local n
    claim
    for ((n = 1; n < $1; n++)); do
        tw handoff t-1 "${n}" >/dev/null
        verdict t-1 changes "${n}" "round ${n} items" >/dev/null
        tw record-verdict t-1
    done
    tw handoff t-1 "$1" >/dev/null
}

# ---------------------------------------------------------------------------------------------
# check-approvals
# ---------------------------------------------------------------------------------------------

complete_t1() {
    sed -i 's/^status: .*/status: completed/' "${T1}"
}

@test "check-approvals: completed without approved fails" {
    git switch -q -c pr
    complete_t1 && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
    assert_output_contains "sets status: completed without the 'approved' tag"
}

@test "check-approvals: completed with approved (inline tags) passes" {
    git switch -q -c pr
    complete_t1
    sed -i 's/^tags: .*/tags: ["x", "approved"]/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
    assert_output_contains "completed with tag 'approved'"
}

@test "check-approvals: block-list tags with and without approved" {
    git switch -q -c pr
    complete_t1
    sed -i 's/^tags: .*/tags:\n  - x\n  - approved/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
    sed -i 's/^  - approved$/  - other/' "${T1}" && commit_all "c2"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
}

@test "check-approvals: a human tag added in the same change does not exempt" {
    git switch -q -c pr
    complete_t1
    sed -i 's/^tags: .*/tags: ["human"]/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
}

@test "check-approvals: a human tag already on the base exempts a human-gate task" {
    sed -i 's/^tags: .*/tags: ["human"]/' "${T1}" && commit_all "human gate"
    git switch -q -c pr
    complete_t1 && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
    assert_output_contains "human-gate task"
}

@test "check-approvals: already-completed tasks and README/worklog edits are not re-checked" {
    complete_t1 && commit_all "legacy completed"
    git switch -q -c pr
    sed -i 's/^title: .*/title: "renamed"/' "${T1}"
    printf 'more\n' >> tasks/README.md
    mkdir -p tasks/grp/.worklogs
    printf -- '---\nid: "t-9"\nstatus: completed\n---\n' > tasks/grp/.worklogs/t-9.md
    commit_all "edits"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
    assert_output_contains "Checked 0 newly completed task(s)"
}

@test "check-approvals: a new task file added as completed without approved fails" {
    git switch -q -c pr
    task_md t-2 completed '"y"' > tasks/grp/t-2-two.md && commit_all "new"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
    assert_output_contains "t-2-two.md"
}

@test "check-approvals: a missing base ref fails loudly" {
    run tw check-approvals no-such-ref
    [ "${status}" -eq 1 ]
    assert_output_contains "base ref 'no-such-ref' not found"
}

@test "check-approvals: works from a subdirectory" {
    git switch -q -c pr
    complete_t1 && commit_all "c"
    cd tasks/grp
    run tw check-approvals main
    [ "${status}" -eq 1 ]
}

@test "check-approvals: a trailing comment on status cannot bypass the guard" {
    git switch -q -c pr
    sed -i 's/^status: .*/status: completed  # done/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
    sed -i 's/^status: .*/status: "completed" # quoted/' "${T1}" && commit_all "c2"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
}

@test "check-approvals: comments in inline and block tags lists do not fail a valid task" {
    git switch -q -c pr
    complete_t1
    sed -i 's/^tags: .*/tags: ["x", "approved"]  # reviewed/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
    sed -i 's/^tags: .*/tags:  # audit trail\n  # reviewer tag below\n  - x  # first\n  - approved  # by reviewer/' "${T1}" && commit_all "c2"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
}

@test "check-approvals: a commented-out approved tag does not count" {
    git switch -q -c pr
    complete_t1
    sed -i 's/^tags: .*/tags:\n  - x\n  # - approved/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
}

@test "check-approvals: a # inside quotes is not a comment" {
    git switch -q -c pr
    complete_t1
    sed -i 's/^tags: .*/tags: ["a #b", "approved"]/' "${T1}" && commit_all "c"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
    sed -i 's/^tags: .*/tags: ["approved #x"]/' "${T1}" && commit_all "c2"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
}

@test "check-approvals: renaming an already-completed task is not re-checked" {
    complete_t1 && commit_all "legacy completed"
    git switch -q -c pr
    mkdir -p tasks/other && git mv "${T1}" tasks/other/t-1-renamed.md && commit_all "mv"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
}

@test "check-approvals: a renamed human-gate task keeps its pre-existing exemption" {
    sed -i 's/^tags: .*/tags: ["human"]/' "${T1}" && commit_all "human gate"
    git switch -q -c pr
    mkdir -p tasks/other && git mv "${T1}" tasks/other/t-1-renamed.md
    sed -i 's/^status: .*/status: completed/' tasks/other/t-1-renamed.md && commit_all "mv+complete"
    run tw check-approvals main
    [ "${status}" -eq 0 ]
}

@test "check-approvals: renamed and newly completed without approved fails" {
    git switch -q -c pr
    git mv "${T1}" tasks/grp/t-1-moved.md
    sed -i 's/^status: .*/status: completed/' tasks/grp/t-1-moved.md && commit_all "mv+complete"
    run tw check-approvals main
    [ "${status}" -eq 1 ]
    assert_output_contains "t-1-moved.md"
}

# ---------------------------------------------------------------------------------------------
# handoff
# ---------------------------------------------------------------------------------------------

@test "handoff: refuses on main, even for an in-progress task" {
    sed -i 's/^status: .*/status: in-progress/' "${T1}" && commit_all "claim on main"
    run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "refusing to commit task state on 'main'"
}

@test "handoff: refuses on a detached HEAD" {
    claim
    git checkout -q --detach HEAD
    run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "detached HEAD"
}

@test "handoff: refuses a pending task" {
    git switch -q -c task/t-1-one
    run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "is 'pending'"
}

@test "handoff: refuses uncommitted code outside tasks/" {
    claim
    printf 'dirty\n' >> src/a.txt
    run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "uncommitted changes outside tasks/"
    printf 'new\n' > src/new.txt && git checkout -q -- src/a.txt
    run tw handoff t-1 1
    [ "${status}" -eq 1 ]   # untracked files count too
}

@test "handoff: rejects rounds outside 1-3 and unknown ids" {
    claim
    run tw handoff t-1 0
    [ "${status}" -eq 1 ]
    run tw handoff t-1 4
    [ "${status}" -eq 1 ]
    assert_output_contains "round must be 1, 2 or 3"
    run tw handoff nope 1
    [ "${status}" -eq 1 ]
    assert_output_contains "no task with id 'nope'"
}

@test "handoff: a failing gate leaves task state and history untouched" {
    claim
    local head
    head="$(git rev-parse HEAD)"
    STUB_GATE_RC=1 run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "failed: fix it before handing off"
    [ "$(fm "${T1}" status)" = "in-progress" ]
    [ ! -e "${WL1}" ]
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ -z "$(git status --porcelain)" ]
}

@test "handoff: success sets in-review, logs, commits only tasks/ and prints one envelope line" {
    claim
    local out
    out="$(tw handoff t-1 1 "tested X" 2>/dev/null)"
    [ "$(fm "${T1}" status)" = "in-review" ]
    grep -q "Worker (Round 1/3): branch=task/t-1-one, worktree=${W}, code=.*just check-template passed (exit 0). tested X Handed off to Reviewer." "${WL1}"
    [ "$(git log -1 --format=%s)" = "chore(tasks): hand off task t-1 for review (round 1/3)" ]
    [ "$(git show --name-only --format= HEAD | cut -d/ -f1 | sort -u)" = "tasks" ]
    [ -z "$(git status --porcelain)" ]
    [ "$(printf '%s\n' "${out}" | wc -l)" -eq 1 ]
    case "${out}" in
        "[HANDOFF:REVIEW] task=t-1 branch=task/t-1-one commit=$(git rev-parse HEAD) round=1/3 worktree=${W} "*) ;;
        *) fail "unexpected envelope: ${out}" ;;
    esac
}

@test "handoff: runs check-template in the template and check in a derived project" {
    claim
    tw handoff t-1 1 >/dev/null 2>&1
    git rm -q .agentic-template && git commit -q -m "derived"
    sed -i 's/^status: .*/status: in-progress/' "${T1}" && commit_all "back"
    tw handoff t-1 2 >/dev/null 2>&1
    run cat "${BATS_TEST_TMPDIR}/gate.log"
    [ "${output}" = $'check-template\ncheck' ]
}

@test "handoff: the same round cannot be handed off twice" {
    claim
    tw handoff t-1 1 >/dev/null 2>&1
    run tw handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "Round 1/3 was already handed off"
}

# Run task-workflow.sh without a git identity: identity variables removed and config-only identity
# (no auto-detection from passwd/hostname), so the result does not depend on the machine. Extra
# NAME=value arguments before `--` are added to the environment.
tw_no_ident() {
    local extra=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do extra+=("$1"); shift; done
    shift
    env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
        GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true \
        "${extra[@]}" bash "${REPO_ROOT}/scripts/task-workflow.sh" "$@"
}

@test "handoff: without a git identity fails before the gate and before any task state change" {
    claim
    local head
    head="$(git rev-parse HEAD)"
    run tw_no_ident -- handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "no git identity"
    assert_output_contains "~/.config/git/config"
    [ ! -e "${BATS_TEST_TMPDIR}/gate.log" ] || fail "the gate ran"
    [ "$(fm "${T1}" status)" = "in-progress" ]
    [ ! -e "${WL1}" ]
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ -z "$(git status --porcelain)" ]
}

@test "handoff: a committer-only or author-only identity is not enough" {
    claim
    run tw_no_ident GIT_COMMITTER_NAME=c GIT_COMMITTER_EMAIL=c@example.invalid -- handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "no git identity"
    run tw_no_ident GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@example.invalid -- handoff t-1 1
    [ "${status}" -eq 1 ]
    assert_output_contains "no git identity"
    [ "$(fm "${T1}" status)" = "in-progress" ]
    [ ! -e "${WL1}" ]
}

@test "handoff: an identity from global config is accepted" {
    claim
    printf '[user]\n\tname = cfg\n\temail = cfg@example.invalid\n' > "${BATS_TEST_TMPDIR}/gitconfig"
    run tw_no_ident GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/gitconfig" -- handoff t-1 1
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(git log -1 --format='%an <%ae>|%cn <%ce>')" = "cfg <cfg@example.invalid>|cfg <cfg@example.invalid>" ]
}

@test "handoff: a later round removes a stale approved tag" {
    claim
    tw handoff t-1 1 >/dev/null 2>&1
    verdict t-1 approve 1 "ok" >/dev/null 2>&1
    tw record-verdict t-1 2>/dev/null
    printf 'late fix\n' >> src/a.txt && commit_all "late fix"
    tw handoff t-1 2 >/dev/null 2>&1
    run fm "${T1}" tags
    assert_output_lacks "approved"
}

# ---------------------------------------------------------------------------------------------
# verdict
# ---------------------------------------------------------------------------------------------

@test "verdict: requires WORKER_TREE, a known kind and a summary" {
    advance_to_round 1 2>/dev/null
    review_clone
    cd "${REV}"
    run tw verdict t-1 approve 1 "ok"
    [ "${status}" -eq 1 ]
    assert_output_contains "set WORKER_TREE"
    WORKER_TREE="${W}" run tw verdict t-1 maybe 1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "verdict must be approve, changes or block"
    WORKER_TREE="${W}" run tw verdict t-1 approve 1 ""
    [ "${status}" -eq 1 ]
    assert_output_contains "summary is required"
}

@test "verdict: refuses a round with no Worker handoff and a duplicate Reviewer round" {
    advance_to_round 1 2>/dev/null
    run verdict t-1 approve 2 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "no 'Worker (Round 2/3)' handoff"
    verdict t-1 approve 1 "ok" >/dev/null 2>&1
    run verdict t-1 approve 1 "again"
    [ "${status}" -eq 1 ]
    assert_output_contains "already recorded"
}

@test "verdict: refuses a task that is not in-review" {
    claim
    run verdict t-1 approve 1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "expected in-review"
}

@test "verdict: approve tags approved, keeps in-review and prints the approval envelope" {
    advance_to_round 1 2>/dev/null
    run verdict t-1 approve 1 "LGTM"
    [ "${status}" -eq 0 ]
    case "${output}" in *"[REVIEW:APPROVED] task=t-1 branch=task/t-1-one round=1/3 "*) ;; *) fail "${output}" ;; esac
    [ "$(fm "${T1}" status)" = "in-review" ]
    [[ "$(fm "${T1}" tags)" == *approved* ]]
    grep -q "Reviewer (Round 1/3): APPROVED — LGTM" "${WL1}"
}

@test "verdict: changes sends the task back to in-progress" {
    advance_to_round 1 2>/dev/null
    run verdict t-1 changes 1 "1) fix foo"
    [ "${status}" -eq 0 ]
    case "${output}" in *"[REVIEW:CHANGES_REQUESTED] task=t-1 branch=task/t-1-one round=1/3 "*) ;; *) fail "${output}" ;; esac
    assert_output_contains "just handoff t-1 2"
    [ "$(fm "${T1}" status)" = "in-progress" ]
    grep -q "Reviewer (Round 1/3): CHANGES_REQUESTED — 1) fix foo" "${WL1}"
}

@test "verdict: changes on Round 3 is refused and block sets blocked (circuit breaker)" {
    advance_to_round 3 2>/dev/null
    run verdict t-1 changes 3 "still broken"
    [ "${status}" -eq 1 ]
    assert_output_contains "use 'block'"
    run verdict t-1 block 3 "deadlock on X"
    [ "${status}" -eq 0 ]
    case "${output}" in *"[ESCALATE:BLOCKED] task=t-1 branch=task/t-1-one round=3/3 "*) ;; *) fail "${output}" ;; esac
    [ "$(fm "${T1}" status)" = "blocked" ]
}

@test "verdict: never commits or stages in the Worker's tree" {
    advance_to_round 1 2>/dev/null
    printf 'wip\n' > src/wip.txt && git add src/wip.txt   # Worker's half-staged work
    local head
    head="$(git rev-parse HEAD)"
    verdict t-1 changes 1 "items" >/dev/null 2>&1
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ "$(git diff --cached --name-only)" = "src/wip.txt" ]
}

# ---------------------------------------------------------------------------------------------
# record-verdict
# ---------------------------------------------------------------------------------------------

@test "record-verdict: refuses on main" {
    run tw record-verdict t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "refusing to commit task state on 'main'"
}

@test "record-verdict: commits the verdict, then fails with nothing to commit" {
    advance_to_round 1 2>/dev/null
    verdict t-1 changes 1 "items" >/dev/null 2>&1
    run tw record-verdict t-1
    [ "${status}" -eq 0 ]
    [ -z "$(git status --porcelain)" ]
    [ "$(git log -1 --format=%s)" = "chore(tasks): record review verdict for task t-1" ]
    run tw record-verdict t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "no task state changes to commit"
}

@test "record-verdict: without a git identity fails and leaves the verdict uncommitted" {
    advance_to_round 1 2>/dev/null
    verdict t-1 changes 1 "items" >/dev/null 2>&1
    local head before
    head="$(git rev-parse HEAD)"
    before="$(git status --porcelain; cat "${WL1}")"
    run tw_no_ident -- record-verdict t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "no git identity"
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ "$(git status --porcelain; cat "${WL1}")" = "${before}" ]
}

@test "record-verdict complete: without a git identity fails before setting completed" {
    advance_to_round 1 2>/dev/null
    verdict t-1 approve 1 "ok" >/dev/null 2>&1
    local before
    before="$(cat "${T1}" "${WL1}")"
    run tw_no_ident -- record-verdict t-1 complete
    [ "${status}" -eq 1 ]
    assert_output_contains "no git identity"
    [ "$(fm "${T1}" status)" = "in-review" ]
    [ "$(cat "${T1}" "${WL1}")" = "${before}" ]
}

@test "record-verdict: rejects a bogus mode" {
    claim
    run tw record-verdict t-1 finish
    [ "${status}" -eq 1 ]
    assert_output_contains "must be 'complete' or empty"
}

@test "record-verdict complete: refuses without the approved tag" {
    advance_to_round 1 2>/dev/null
    verdict t-1 changes 1 "items" >/dev/null 2>&1
    run tw record-verdict t-1 complete
    [ "${status}" -eq 1 ]
    assert_output_contains "has no 'approved' tag"
}

@test "record-verdict complete: refuses unreviewed changes outside tasks/" {
    advance_to_round 1 2>/dev/null
    verdict t-1 approve 1 "ok" >/dev/null 2>&1
    printf 'late\n' >> src/a.txt
    run tw record-verdict t-1 complete
    [ "${status}" -eq 1 ]
    assert_output_contains "were never reviewed"
    [ "$(fm "${T1}" status)" = "in-review" ]
}

@test "record-verdict complete: sets completed, keeps approved, and passes check-approvals" {
    advance_to_round 1 2>/dev/null
    verdict t-1 approve 1 "ok" >/dev/null 2>&1
    run tw record-verdict t-1 complete
    [ "${status}" -eq 0 ]
    [ "$(fm "${T1}" status)" = "completed" ]
    [[ "$(fm "${T1}" tags)" == *approved* ]]
    [ -z "$(git status --porcelain)" ]
    [ "$(git log -1 --format=%s)" = "chore(tasks): complete task t-1 (approved)" ]
    run tw check-approvals main
    [ "${status}" -eq 0 ]
}

# ---------------------------------------------------------------------------------------------
# active
# ---------------------------------------------------------------------------------------------

@test "active: says so when there are no task branches" {
    run tw active
    [ "${status}" -eq 0 ]
    assert_output_contains "No local task/* branches."
}

@test "active: lists each task branch with its committed status and tags, read-only" {
    advance_to_round 1 2>/dev/null
    verdict t-1 approve 1 "ok" >/dev/null 2>&1
    tw record-verdict t-1 complete 2>/dev/null
    git switch -q main
    git branch task/empty main
    run tw active
    [ "${status}" -eq 0 ]
    printf '%s\n' "${output}" | grep -Eq '^task/t-1-one +t-1 +completed +.*approved' || fail "${output}"
    printf '%s\n' "${output}" | grep -Eq '^task/empty +- +\(no task state committed\)' || fail "${output}"
    [ -z "$(git status --porcelain)" ]
    [ "$(git branch --show-current)" = "main" ]
}
