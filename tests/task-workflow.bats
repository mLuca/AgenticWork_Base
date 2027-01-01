#!/usr/bin/env bats
# scripts/task-workflow.sh: ADR-0006 lifecycle helpers (handoff, verdict, record-verdict,
# check-approvals, active, reopen). Uses the real `taskmd`; only the verification gate (`just`) is stubbed.

bats_require_minimum_version 1.5.0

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
    STUB_GATE_RC=1 run --separate-stderr tw handoff t-1 1
    [ "${status}" -eq 1 ]
    [ -z "${output}" ] || fail "an envelope: ${output}"
    [[ "${stderr}" == *"just check-template failed"*"before handing off"* ]] || fail "${stderr}"
    [ ! -e "$(git rev-parse --git-path agenticwork-gate-passed)" ]
    [ "$(fm "${T1}" status)" = "in-progress" ]
    [ ! -e "${WL1}" ]
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ -z "$(git status --porcelain)" ]
}

@test "handoff: success sets in-review, logs, commits only tasks/ and prints one envelope line" {
    claim
    local out code
    code="$(git rev-parse HEAD)"
    out="$(tw handoff t-1 1 "tested X" 2>/dev/null)"
    [ "$(fm "${T1}" status)" = "in-review" ]
    grep -q "Worker (Round 1/3): branch=task/t-1-one, worktree=${W}, just check-template passed (exit 0) at ${code}. tested X Handed off to Reviewer." "${WL1}"
    [ "$(git log -1 --format=%s)" = "chore(tasks): hand off task t-1 for review (round 1/3)" ]
    [ "$(git show --name-only --format= HEAD | cut -d/ -f1 | sort -u)" = "tasks" ]
    [ -z "$(git status --porcelain)" ]
    [ "$(printf '%s\n' "${out}" | wc -l)" -eq 1 ]
    case "${out}" in
        "[HANDOFF:REVIEW] task=t-1 branch=task/t-1-one commit=$(git rev-parse HEAD) round=1/3 worktree=${W} gate=check-template passed at ${code} "*) ;;
        *) fail "unexpected envelope: ${out}" ;;
    esac
}

@test "handoff: the envelope, the worklog and the record name the commit the gate ran on" {
    claim
    sed -i '2i git rev-parse HEAD > "'"${BATS_TEST_TMPDIR}"'/gate.head"' "${STUBS}/just"
    printf '\nnote\n' >> "${T1}" # uncommitted task state is part of the handoff commit
    run --separate-stderr tw handoff t-1 1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    local ran
    ran="$(cat "${BATS_TEST_TMPDIR}/gate.head")"
    [ "${ran}" = "$(git rev-parse HEAD~1)" ]
    assert_output_contains " gate=check-template passed at ${ran} "
    assert_output_lacks "verify \`just"
    grep -q "just check-template passed (exit 0) at ${ran}\." "${WL1}"
    [ "$(cat "$(git rev-parse --git-path agenticwork-gate-passed)")" = "check-template ${ran}" ]
}

@test "handoff: the envelope asks the Reviewer for its own gate run where just publish can't get to one" {
    unset GH_TOKEN GITHUB_TOKEN
    printf '.env\n' >> .git/info/exclude
    claim
    local tier own="so repeat \`just check-template\` in your clone"
    run --separate-stderr tw handoff t-1 1 # no token
    assert_output_contains "${own}"
    for tier in 2 1; do
        git switch -q main
        printf '{"github": {"tier": %s}}\n' "${tier}" > .agenticwork.json
        commit_all "tier ${tier}"
        git switch -q task/t-1-one
        git reset -q --hard "$(git log --format=%H --grep='^claim$')"
        printf 'GH_TOKEN=tok-secret\n' > .env
        run --separate-stderr tw handoff t-1 1
        [ "${status}" -eq 0 ] || fail "${stderr}"
        [[ "${output}${stderr}" != *tok-secret* ]] || fail "the token was printed"
        if [ "${tier}" = 2 ]; then
            assert_output_lacks "${own}"
            assert_output_contains "rely on that gate run and repeat neither it nor a linter or whole test file that it covers, unless the skill names a reason"
        else
            assert_output_contains "${own}"
        fi
    done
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
    # shellcheck disable=SC2088 # the literal text of the message, not a path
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

# --- handoff: does the Reviewer get a new context? (tpl-051) ---

# other_worker: a second Worker in its own worktree, with task t-2 in progress. T2 is its task file.
other_worker() {
    git switch -q main 2>/dev/null || true
    task_md t-2 pending '"x"' > tasks/grp/t-2-two.md
    commit_all "second task"
    O="${BATS_TEST_TMPDIR}/other"
    git worktree add -q "${O}" -b task/t-2-two
    T2="${O}/tasks/grp/t-2-two.md"
    sed -i 's/^status: .*/status: in-progress/' "${T2}"
    (cd "${O}" && commit_all "claim t-2")
}

# hand_off <id> <round>: stdout goes to the file `envelope`, and stderr to $output.
hand_off() { run --separate-stderr tw handoff "$@"; printf '%s\n' "${output}" > "${BATS_TEST_TMPDIR}/envelope"; output="${stderr}"; }

assert_reset() {
    [ "${status}" -eq 0 ] || fail "exit ${status}: ${output}"
    assert_output_contains "Send /clear to the Reviewer first"
    assert_output_lacks "Do not send /clear"
}

# assert_no_reset <text of the reason>
assert_no_reset() {
    [ "${status}" -eq 0 ] || fail "exit ${status}: ${output}"
    assert_output_contains "Do not send /clear"
    assert_output_contains "$1"
    assert_output_lacks "Send /clear"
}

@test "handoff: round 1 asks for a new Reviewer context, on stderr only" {
    other_worker
    claim
    hand_off t-1 1
    assert_reset
    [ "$(wc -l < "${BATS_TEST_TMPDIR}/envelope")" -eq 1 ]
    grep -q '^\[HANDOFF:REVIEW\] task=t-1 .* with the envelope it prints\.$' "${BATS_TEST_TMPDIR}/envelope"
    run cat "${BATS_TEST_TMPDIR}/envelope"
    assert_output_lacks "/clear"
}

@test "handoff: round 1 keeps the context while another task is under review" {
    other_worker
    claim
    (cd "${O}" && tw handoff t-2 1 >/dev/null 2>&1)
    hand_off t-1 1
    assert_no_reset "t-2"
}

@test "handoff: an open review counts if only the other working tree's file says so" {
    other_worker
    claim
    sed -i 's/^status: .*/status: in-review/' "${T2}"
    [ "$(fm <(git show task/t-2-two:tasks/grp/t-2-two.md) status)" = in-progress ]
    hand_off t-1 1
    assert_no_reset "t-2"
}

@test "handoff: a review with a verdict is closed, also while the verdict is uncommitted" {
    other_worker
    claim
    git branch -q start
    (cd "${O}" && tw handoff t-2 1 >/dev/null 2>&1)
    local kind
    for kind in approve changes block; do
        (cd "${REPO_ROOT}" && WORKER_TREE="${O}" tw verdict t-2 "${kind}" 1 "done" >/dev/null 2>&1)
        [ -n "$(git -C "${O}" status --porcelain)" ] || fail "${kind}: the verdict is committed"
        hand_off t-1 1
        assert_reset
        git -C "${O}" checkout -q -- . && git -C "${O}" clean -qfd
        git reset -q --hard start
    done
    hand_off t-1 1
    assert_no_reset "t-2"   # without a verdict it is still open
}

@test "handoff: rounds 2 and 3 keep the Reviewer's context" {
    advance_to_round 1
    local n
    for n in 2 3; do
        verdict t-1 changes "$((n - 1))" "items" >/dev/null 2>&1
        tw record-verdict t-1 2>/dev/null
        hand_off t-1 "${n}"
        assert_no_reset "Round ${n}/3"
    done
}

@test "handoff: task files that can't be read mean no reset, and the handoff still succeeds" {
    other_worker
    claim
    git branch -q start
    : > "${T2}"                                   # caught in the middle of a write
    hand_off t-1 1
    assert_no_reset "${T2}"
    git reset -q --hard start
    if [ "$(id -u)" -ne 0 ]; then                 # root can read everything
        git -C "${O}" checkout -q -- .
        chmod 000 "${T2}"
        hand_off t-1 1
        assert_no_reset "${T2}"
        git reset -q --hard start
    fi
    rm -rf "${O}"                                 # git still lists the worktree
    hand_off t-1 1
    assert_no_reset "${O}"
}

@test "handoff: a worktree on a fix/* branch counts as an open review (Fast Lane, no task file)" {
    claim
    git worktree add -q "${BATS_TEST_TMPDIR}/fast lane" -b fix/typo main
    hand_off t-1 1
    assert_no_reset "fix/typo"
    assert_output_contains "${BATS_TEST_TMPDIR}/fast lane"
    [ "$(wc -l < "${BATS_TEST_TMPDIR}/envelope")" -eq 1 ]
    grep -q '^\[HANDOFF:REVIEW\] task=t-1 .* with the envelope it prints\.$' "${BATS_TEST_TMPDIR}/envelope"
    run cat "${BATS_TEST_TMPDIR}/envelope"
    assert_output_lacks "fix/typo"
}

@test "handoff: a fix/* branch without a worktree and a plan/* worktree don't prevent the reset" {
    claim
    git branch -q fix/typo main
    git worktree add -q "${BATS_TEST_TMPDIR}/plan" -b plan/next main
    hand_off t-1 1
    assert_reset
}

@test "handoff: notes without frontmatter and the README under tasks/ are no unreadable tasks" {
    other_worker
    claim
    echo "just a note" > "${O}/tasks/notes.md"
    hand_off t-1 1
    assert_reset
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

@test "rounds: notes that mention other rounds block neither the verdict nor the next handoff" {
    claim
    tw handoff t-1 1 "see Worker (Round 2/3): later, and Reviewer (Round 1/3): too" >/dev/null 2>&1
    run verdict t-1 changes 1 "fix it before Worker (Round 2/3): x and Reviewer (Round 2/3): y"
    [ "${status}" -eq 0 ] || fail "${output}"
    tw record-verdict t-1 2>/dev/null
    run tw handoff t-1 2
    [ "${status}" -eq 0 ] || fail "${output}"
    run verdict t-1 approve 2 "ok"
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "rounds: a line that starts with a round but has no colon is not an entry" {
    claim
    tw handoff t-1 1 "$(printf 'plan:\nWorker (Round 2/3) starts later\nReviewer (Round 1/3) comes next')" >/dev/null 2>&1
    run verdict t-1 changes 1 "fix it"
    [ "${status}" -eq 0 ] || fail "${output}"
    run tw handoff t-1 2
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "verdict: a mention of the round is no Worker handoff" {
    claim
    tw handoff t-1 1 "not yet Worker (Round 2/3): x" >/dev/null 2>&1
    run verdict t-1 approve 2 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "no 'Worker (Round 2/3)' handoff"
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

# ---------------------------------------------------------------------------------------------
# reopen (spec 0001 §4.3; GitHub is the stub of stub-gh.bash, pushes land in a local bare repository)
# ---------------------------------------------------------------------------------------------

PR=https://github.com/acme/widgets/pull/7

# published <round>: t-1 was approved in that round, completed and published. Then stub GitHub.
published() {
    advance_to_round "$1" 2>/dev/null
    verdict t-1 approve "$1" "ok" >/dev/null 2>&1
    tw record-verdict t-1 complete 2>/dev/null
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GIT_ASKPASS SSH_ASKPASS
    BARE="${BATS_TEST_TMPDIR}/remote.git"
    git init -q --bare -b main "${BARE}"
    git push -q "${BARE}" main task/t-1-one
    git remote add origin https://github.com/acme/widgets.git
    stub_git_push_setup "${BARE}"
    printf '.env\n' >> .git/info/exclude
    printf 'GH_TOKEN=tok-re\n' > .env
    HEAD0="$(git rev-parse HEAD)"
}

# github <isDraft>: every GitHub call works and the branch has an open PR.
github() {
    stub_gh_respond 'api *rules/branches/main*' '[{"type":"pull_request"},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Completed tasks carry the approved tag"}]}}]'
    stub_gh_respond 'pr list *' "[{\"url\":\"https://github.com/acme/widgets/pull/99\",\"isDraft\":false,\"isCrossRepository\":true},{\"url\":\"${PR}\",\"isDraft\":$1,\"isCrossRepository\":false}]"
    stub_gh_respond 'pr ready *'
    stub_gh_respond 'pr comment *'
}

remote_tip() { git -C "${BARE}" rev-parse refs/heads/task/t-1-one; }

# assert_reopened <status>: one new commit with only tasks/, the new status, and no approved tag.
assert_reopened() {
    [ "$(git rev-parse HEAD~1)" = "${HEAD0}" ] || fail "expected exactly one new commit"
    [ "$(git show --name-only --format= HEAD | cut -d/ -f1 | sort -u)" = tasks ]
    [ -z "$(git status --porcelain)" ]
    [ "$(fm "${T1}" status)" = "$1" ] || fail "status: $(fm "${T1}" status)"
    [[ "$(fm "${T1}" tags)" != *approved* ]] || fail "still approved"
}

@test "reopen: rounds 1 and 2 go back to in-progress and the PR back to a draft" {
    published 1
    github false
    out="$(tw reopen t-1 "CI red: https://github.com/acme/widgets/actions/runs/100" 2>/dev/null)"
    [ "${out}" = "[TASK:REOPENED] task=t-1 next_round=2" ] || fail "${out}"
    assert_reopened in-progress
    grep -q "Round 1/3.*CI red: https://github.com/acme/widgets/actions/runs/100" "${WL1}"
    grep -q "pr ready ${PR} .*--undo" "${STUB_GH_LOG}"
    [ "$(remote_tip)" = "${HEAD0}" ]   # nothing is pushed until the next publish
    # The loop goes on: round 2 can be handed off, approved, completed and reopened again.
    tw handoff t-1 2 >/dev/null 2>&1
    verdict t-1 approve 2 "ok" >/dev/null 2>&1
    tw record-verdict t-1 complete 2>/dev/null
    out="$(tw reopen t-1 "human asked for X" 2>/dev/null)"
    [ "${out}" = "[TASK:REOPENED] task=t-1 next_round=3" ] || fail "${out}"
}

@test "reopen: a draft PR, or none, needs no change on GitHub" {
    published 1
    github true
    run tw reopen t-1 "conflict"
    [ "${status}" -eq 0 ] || fail "${output}"
    run grep 'pr ready' "${STUB_GH_LOG}"
    [ "${status}" -ne 0 ]
    git reset -q --hard "${HEAD0}"
    stub_gh_reset
    stub_gh_respond 'pr list *' '[]'
    run tw reopen t-1 "conflict"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_reopened in-progress
}

@test "reopen: after round 3 the task is blocked, pushed, drafted and commented" {
    published 3
    github false
    out="$(tw reopen t-1 "still red, it's stuck" 2>/dev/null)"
    [[ "${out}" == "[ESCALATE:BLOCKED] task=t-1 branch=task/t-1-one round=3/3 "* ]] || fail "${out}"
    [ "$(wc -l <<<"${out}")" -eq 1 ]
    assert_reopened blocked
    [ "$(remote_tip)" = "$(git rev-parse HEAD)" ]
    run cat "${STUB_GIT_LOG}"
    assert_output_lacks "force"
    run cat "${STUB_GH_LOG}"
    assert_output_contains "pr ready ${PR} -R acme/widgets --undo"
    assert_output_contains "pr comment ${PR} -R acme/widgets --body"
    assert_output_contains "still red, it's stuck"
}

@test "reopen: a failed push after round 3 keeps the commit, prints the host commands and exits 3" {
    published 3
    for why in token workflow rules other; do
        git reset -q --hard "${HEAD0}"
        stub_gh_reset
        rm -f "${STUB_GIT_REJECT}"
        printf 'GH_TOKEN=tok-re\n' > .env
        [ "${why}" = rules ] || github false
        case "${why}" in
            token) rm .env ;;
            workflow) stub_git_push_reject 'refusing to allow a Personal Access Token to create or update workflow `x` without `workflow` scope' ;;
            rules) stub_gh_respond 'api *' '[]' ;;
            other) stub_git_push_reject 'remote: Internal Server Error' ;;
        esac
        run --separate-stderr tw reopen t-1 "it's stuck"
        [ "${status}" -eq 3 ] || fail "${why}: exit ${status}" "${stderr}"
        [[ "${output}" == "[ESCALATE:BLOCKED]"* ]] || fail "${why}: ${output}"
        output="${stderr}"
        [ "$(grep -c '^    git push origin task/t-1-one$' <<<"${output}")" -eq 1 ] || fail "${why}: ${output}"
        assert_output_contains "    gh pr ready task/t-1-one --undo"
        assert_output_contains "    gh pr comment task/t-1-one --body '"
        assert_output_contains "it'\\''s stuck'"
        assert_reopened blocked
        [ "$(remote_tip)" = "${HEAD0}" ]
        run grep -E 'pr (ready|comment)' "${STUB_GH_LOG}"
        [ "${status}" -ne 0 ] || fail "${why}: ${output}"
    done
}

@test "reopen: without a token the state changes and the GitHub step is left to the host" {
    published 1
    rm .env
    run --separate-stderr tw reopen t-1 "conflict"
    [ "${status}" -eq 3 ]
    [ "${output}" = "[TASK:REOPENED] task=t-1 next_round=2" ]
    [[ "${stderr}" == *"    gh pr ready task/t-1-one --undo"* && "${stderr}" != *"git push"* ]] || fail "${stderr}"
    assert_reopened in-progress
    [ ! -s "${STUB_GH_LOG}" ]
}

# declare_config <json>: main gets this .agenticwork.json; the task branch stays checked out.
declare_config() {
    git switch -q main
    printf '%s\n' "$1" > .agenticwork.json
    commit_all "config"
    git switch -q task/t-1-one
}

@test "reopen: below tier 2 the state changes and every GitHub step is left to the host" {
    published 1
    github false
    for tier in 0 1; do
        declare_config "{\"github\": {\"tier\": ${tier}}}"
        for origin in https://github.com/acme/widgets.git git@github.com:acme/widgets.git; do
            git reset -q --hard "${HEAD0}"
            git remote set-url origin "${origin}"
            GH_TOKEN=tok-re run --separate-stderr tw reopen t-1 "conflict"
            [ "${status}" -eq 3 ] || fail "tier ${tier}, ${origin}: exit ${status}" "${stderr}"
            [ "${output}" = "[TASK:REOPENED] task=t-1 next_round=2" ]
            [[ "${stderr}" == *"declares tier ${tier}"*"    gh pr ready task/t-1-one --undo"* && "${stderr}" != *"no GH_TOKEN"* ]] || fail "${stderr}"
            assert_reopened in-progress
        done
    done
    [ ! -s "${STUB_GH_LOG}" ]
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "reopen: below tier 2 nothing is pushed after round 3, and all commands are left to the host" {
    published 3
    github false
    for tier in 0 1; do
        declare_config "{\"github\": {\"tier\": ${tier}}}"
        for origin in https://github.com/acme/widgets.git git@github.com:acme/widgets.git; do
            git reset -q --hard "${HEAD0}"
            git remote set-url origin "${origin}"
            run --separate-stderr tw reopen t-1 "stuck"
            [ "${status}" -eq 3 ] || fail "tier ${tier}, ${origin}: exit ${status}" "${stderr}"
            [[ "${output}" == "[ESCALATE:BLOCKED]"* ]] || fail "${output}"
            [[ "${stderr}" == *"declares tier ${tier}"* && "${stderr}" != *"push failed"* ]] || fail "${stderr}"
            for command in "git push origin task/t-1-one" "gh pr ready task/t-1-one --undo" "gh pr comment task/t-1-one --body"; do
                [ "$(grep -c "^    ${command}" <<<"${stderr}")" -eq 1 ] || fail "${command}: ${stderr}"
            done
            assert_reopened blocked
        done
    done
    [ ! -s "${STUB_GH_LOG}" ]
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "reopen: with merge gate approval, round 3 pushes only if main requires an approval" {
    published 3
    declare_config '{"github": {"merge_gate": "approval"}}'
    github false # main has a pull_request rule, but none that requires an approval
    run --separate-stderr tw reopen t-1 "stuck"
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${stderr}"
    [[ "${output}" == "[ESCALATE:BLOCKED]"* ]] || fail "${output}"
    [[ "${stderr}" == *"just setup-github"*"    git push origin task/t-1-one"* ]] || fail "${stderr}"
    assert_reopened blocked
    [ ! -s "${STUB_GIT_LOG}" ]
    [ "$(remote_tip)" = "${HEAD0}" ]

    git reset -q --hard "${HEAD0}"
    stub_gh_reset
    stub_gh_respond 'api *rules/branches/main*' "$(jq -cs 'map(.rules) | add' "${REPO_ROOT}"/.github/rulesets/{main,approval-main}.json)"
    github false
    run --separate-stderr tw reopen t-1 "stuck"
    [ "${status}" -eq 0 ] || fail "exit ${status}" "${stderr}"
    [ "$(remote_tip)" = "$(git rev-parse HEAD)" ]
}

@test "reopen: an invalid config on main stops it before anything changes" {
    published 1
    github false
    declare_config '{"github": {"tier": "2"}}'
    run tw reopen t-1 "conflict"
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains '"github.tier"'
    [ "$(git rev-parse HEAD)" = "${HEAD0}" ]
    [ -z "$(git status --porcelain)" ]
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "reopen: on a branch older than a setting on main nothing changes, and the way out reopens the task" {
    mkdir scripts
    cp "${REPO_ROOT}"/scripts/{agent-*,task-workflow}.sh scripts/
    commit_all "scripts"
    published 1
    github false
    git switch -q main
    old="$(git rev-parse main)"
    teach_reader scripts/agent-config.sh
    printf '{"pr": {"new_key": true}}\n' > .agenticwork.json
    commit_all "new key"
    git update-ref refs/remotes/origin/main HEAD
    # Only the main checkout can sync here; the way out has to do it.
    new="$(git rev-parse HEAD)"
    git reset -q --hard "${old}"
    printf '#!/usr/bin/env bash\n[ "$1" = sync-main ] && git merge -q --ff-only %s\n' "${new}" > "${STUBS}/just"
    git worktree add -q "${BATS_TEST_TMPDIR}/wt" task/t-1-one
    cd "${BATS_TEST_TMPDIR}/wt"

    run --separate-stderr bash scripts/task-workflow.sh reopen t-1 "it's red: https://x/y?z"
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [[ "${stderr}" == *'"pr.new_key": unknown key'* ]] || fail "${stderr}"
    [ "$(git rev-parse HEAD)" = "${HEAD0}" ]
    [ -z "$(git status --porcelain)" ]
    [ ! -s "${STUB_GH_LOG}" ]

    run --separate-stderr bash -c "$(way_out "${stderr}")"
    [ "${status}" -eq 0 ] || fail "exit ${status}" "${stderr}"
    [ "${output}" = "[TASK:REOPENED] task=t-1 next_round=2" ] || fail "${output}"
    [ "$(git rev-parse HEAD~1)" = "${HEAD0}" ]
    grep -qF "reopened after Round 1/3: it's red: https://x/y?z" "${WL1}" || fail "$(cat "${WL1}")"
}

@test "reopen: a GitHub error after the commit is reported with what is left to do" {
    published 1
    stub_gh_respond --rc 1 --stderr "HTTP 502" 'pr list *'
    run --separate-stderr tw reopen t-1 "conflict"
    [ "${status}" -eq 1 ]
    [ "${output}" = "[TASK:REOPENED] task=t-1 next_round=2" ]
    [[ "${stderr}" == *"gh pr ready task/t-1-one --undo"* ]] || fail "${stderr}"
    assert_reopened in-progress
}

@test "reopen: a rejected token exits 3 and prints what is left once" {
    published 3
    for call in 'pr list' 'pr ready' 'pr comment'; do
        git reset -q --hard "${HEAD0}"
        git push -q -f "${BARE}" task/t-1-one
        stub_gh_reset
        stub_gh_respond --rc 1 --stderr "gh: Bad credentials (HTTP 401)" "${call} *"
        github false
        run --separate-stderr tw reopen t-1 "stuck"
        [ "${status}" -eq 3 ] || fail "${call}: exit ${status}" "${stderr}"
        [[ "${output}" == "[ESCALATE:BLOCKED]"* ]] || fail "${call}: ${output}"
        [ "$(remote_tip)" = "$(git rev-parse HEAD)" ]
        undo=1
        [ "${call}" != 'pr comment' ] || undo=0
        [ "$(grep -c '^    gh pr ready' <<<"${stderr}")" -eq "${undo}" ] || fail "${call}: ${stderr}"
        [ "$(grep -c '^    gh pr comment' <<<"${stderr}")" -eq 1 ] || fail "${call}: ${stderr}"
        [[ "${stderr}" != *"    git push"* ]] || fail "${call}: ${stderr}"
    done
}

@test "reopen: refuses during a merge or with uncommitted task state, and changes nothing" {
    published 1
    github false
    printf 'by hand\n' >> "${T1}"
    run tw reopen t-1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "uncommitted changes"
    git checkout -q -- tasks
    git switch -q -c other main && printf 'z\n' > src/z.txt && commit_all "other"
    git switch -q task/t-1-one && git merge -q --no-commit --no-ff other >/dev/null 2>&1
    run tw reopen t-1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "merge is in progress"
    [ "$(fm "${T1}" status)" = completed ]
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "reopen: without a git identity nothing changes" {
    published 1
    github false
    before="$(cat "${T1}" "${WL1}")"
    run tw_no_ident -- reopen t-1 "conflict"
    [ "${status}" -eq 1 ]
    assert_output_contains "no git identity"
    [ "$(cat "${T1}" "${WL1}")" = "${before}" ]
    [ "$(git rev-parse HEAD)" = "${HEAD0}" ]
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "reopen: refuses main, foreign branches, unpublished states and an empty reason" {
    run tw reopen t-1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "refusing to commit task state on 'main'"
    claim
    run tw reopen t-1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "is 'in-progress'"
    # Completed by hand: there is no round to continue from.
    sed -i 's/^status: .*/status: completed/' "${T1}" && commit_all "by hand"
    run tw reopen t-1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "no handoff"
    for args in "t-1" "" "t-1 a b"; do
        # shellcheck disable=SC2086 # split on purpose
        run tw reopen ${args}
        [ "${status}" -eq 1 ] || fail "'${args}'"
    done
    run tw reopen t-1 "  "
    [ "${status}" -eq 1 ]
    git switch -q -c task/t-2-other
    run tw reopen t-1 "x"
    [ "${status}" -eq 1 ]
    assert_output_contains "not a branch of task t-1"
}

@test "reopen: a note line without the colon does not count as a round" {
    published 1
    github true
    taskmd worklog t-1 --add "$(printf 'plan:\nWorker (Round 3/3) is not needed')" >/dev/null
    commit_all "note"
    run tw reopen t-1 "again"
    assert_output_contains "next_round=2"
}

@test "reopen: the reason cannot pass for a worklog entry of another round" {
    published 1
    github true
    run tw reopen t-1 "$(printf 'see:\nWorker (Round 2/3): x\nWorker (Round 3/3): y')"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "next_round=2"
    tw handoff t-1 2 >/dev/null 2>&1
    verdict t-1 approve 2 "ok" >/dev/null 2>&1
    tw record-verdict t-1 complete 2>/dev/null
    run tw reopen t-1 "again"
    assert_output_contains "next_round=3"
}
