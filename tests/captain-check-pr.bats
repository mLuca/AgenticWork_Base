#!/usr/bin/env bats
# scripts/captain.sh check-pr: the run, the PR itself, its tasks and the review (spec 0004 §4.5; ADR-0015)
# More of check-pr: captain-check-pr-rules.bats and captain-protected.bats.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
}

@test "check-pr passes for an agent's approved task, and prints author, method and gate changes" {
    project
    task_pr
    refs="$(git -C "${HUB}/widgets.git" for-each-ref)"
    mergeable
    [ "${output}" = "PR #5 (task/t-1-do-it) may be merged at ${SHA}.
Author: agents
Merge method: merge
Gate changes: none" ] || fail "${output}"
    [ -z "${stderr}" ] || fail "${stderr}"
    [ "$(git -C "${HUB}/widgets.git" for-each-ref)" = "${refs}" ]
    [ "$(git -C "${CLONE}" symbolic-ref HEAD)" = refs/heads/main ]
    [ -z "$(git -C "${CLONE}" status --porcelain)" ]
    [ "$(grep -c '^pr view' "${CALLS}")" -eq 1 ] || fail "the PR was read more than once"
}

@test "check-pr refuses unusable arguments before anything is called" {
    project
    task_pr
    : > "${CALLS}"
    before="$(git -C "${CLONE}" rev-parse HEAD)"
    in_seed checkout -q main
    echo x > "${SEED}/src/new"
    push_main "newer"
    for pr in "" 0 05 5x '#5' -5 5/files 12345678901 https://github.com/acme/widgets/pull/5; do
        refused "ERROR: captain.sh: " captain check-pr "${pr}" "${SHA}" --key "${KEY}"
    done
    for sha in "" "${SHA:0:39}" "${SHA}0" "${SHA:0:12}" main "${SHA:0:39}g" "${SHA:0:39}A"; do
        refused "40 characters" captain check-pr 5 "${sha}" --key "${KEY}"
    done
    refused "one PR and one commit" captain check-pr 5 "${SHA}" 6 --key "${KEY}"
    refused "needs --key" captain check-pr 5 "${SHA}"
    refused "needs a value" captain check-pr 5 "${SHA}" --key
    refused "needs a value" check_pr --reviewer
    refused "needs a name" check_pr --reviewer " "
    refused "one line" check_pr --reviewer $'a\nb'
    refused "unknown option: --force" check_pr --force
    refused "unknown option: --kex" captain check-pr 5 "${SHA}" "--kex=${KEY}"
    assert_output_lacks "${KEY}"
    assert_no_gh
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "${before}" ]
}

@test "check-pr brings the clone up to date first, and stops if that changes the script" {
    project
    task_pr
    in_seed checkout -q main
    echo '# newer' >> "${SEED}/scripts/captain.sh"
    push_main "a newer script"
    : > "${CALLS}"
    unreadable "changed captain.sh itself"
    assert_no_gh
    if git -C "${CLONE}" cat-file -e "${SHA}" 2>/dev/null; then fail "the PR was fetched"; fi
}

@test "condition run: a wrong key, a run that is over, a damaged record and no run" {
    project
    task_pr
    : > "${CALLS}"
    right="${KEY}"
    KEY=0123456789abcdef0123456789abcdef
    not_mergeable run "doesn't belong to the active run"
    KEY="${right}"
    now_is "$(($(date +%s) + 7200))"
    sed -i "s/^ends=.*/ends=$(($(cat "${HUB}/now") - 1))/" "${RECORD}"
    not_mergeable run "time limit"
    echo x >> "${RECORD}"
    not_mergeable run "damaged"
    mv "${RECORD}" "${BATS_TEST_TMPDIR}/record"
    not_mergeable run "no active run"
    assert_no_gh
}

@test "conditions project, login and approval rule are those of a start" {
    project
    task_pr
    echo '{"viewerPermission":"WRITE"}' > "${HUB}/repo.json"
    not_mergeable login "WRITE"
    echo '{"viewerPermission":"ADMIN"}' > "${HUB}/repo.json"
    "${REAL_JQ}" .rules "${REPO_ROOT}/.github/rulesets/main.json" > "${HUB}/rules.json"
    not_mergeable "approval rule" "requires an approval"
    in_seed checkout -q main
    config false approval
    push_main "no Captain any more"
    not_mergeable project "captain.allowed is false"
    config true human
    push_main "another gate"
    not_mergeable project "github.merge_gate is human"
}

@test "conditions of the PR itself: state, draft, base, fork, branch, head and mergeable" {
    project
    task_pr
    cp "${HUB}/pr.json" "${HUB}/good.json"
    while IFS='|' read -r change condition text; do
        cp "${HUB}/good.json" "${HUB}/pr.json"
        pr_is "${change}"
        not_mergeable "${condition}" "${text}" --reviewer codex
    done <<'CASES'
.state = "MERGED"|state|MERGED
.state = "CLOSED"|state|CLOSED
.isDraft = true|draft|draft
.baseRefName = "release"|base|release
.isCrossRepository = true|fork|fork
.headRefName = "dependabot/npm/x"|branch|dependabot/npm/x
.headRefName = "main"|branch|main
.headRefName = "task/"|branch|task/
.headRefName = "x/task/t-1-a"|branch|x/task/t-1-a
.headRefOid = "0123456789012345678901234567890123456789"|head|0123456789012345678901234567890123456789
.mergeable = "CONFLICTING"|mergeable|CONFLICTING
.mergeable = "UNKNOWN"|mergeable|Run this again
.mergeable = "NEW"|mergeable|NEW
CASES
}

@test "a push between GitHub's answer and the fetch is caught" {
    project
    task_pr
    echo three > "${SEED}/src/a.txt"
    in_seed commit -qam "pushed later"
    in_seed push -q "${HUB}/widgets.git" HEAD:refs/pull/5/head
    not_mergeable head "$(in_seed rev-parse HEAD)"
}

@test "an answer about the PR that can't be read stops with exit code 1" {
    project
    task_pr
    cp "${HUB}/pr.json" "${HUB}/good.json"
    for change in 'del(.headRefOid)' '.headRefOid = "abc"' '.isDraft = null' '.isCrossRepository = null' '.author = null' \
        '.headRefName = null' '.mergeable = null' '.state = ""' '.headRefName = "task/t-1-a\nmore"' '{}'; do
        cp "${HUB}/good.json" "${HUB}/pr.json"
        pr_is "${change}"
        unreadable "GitHub's answer about PR #5"
    done
    echo 'oops' > "${HUB}/pr.json"
    unreadable "could not read PR #5"
    cp "${HUB}/good.json" "${HUB}/pr.json"
    echo '{}' > "${HUB}/user.json"
    unreadable "your gh login"
    echo '{"login":"human"}' > "${HUB}/user.json"
    git -C "${HUB}/widgets.git" update-ref -d refs/pull/5/head
    unreadable "could not fetch PR #5"
}

@test "condition human task: completing one is refused on every kind of branch, also if it moves" {
    project
    for name in plan/x fix/x task/h-1-x; do
        branch "${name}"
        task sub/h-1.md h-1 completed human approved
        open_pr
        not_mergeable "human task" "h-1 (tasks/sub/h-1.md)" --reviewer codex
    done
    # Without the tag, moved, and next to an approved task
    branch task/t-1-x
    task t-1.md t-1 completed approved
    in_seed rm -q tasks/sub/h-1.md
    task $'other/m\xc3\xb6ved "it".md' h-1 completed approved
    open_pr
    not_mergeable "human task" $'h-1 (tasks/other/m\xc3\xb6ved "it".md)' --reviewer codex
    # With another id in the same file
    branch plan/x
    task sub/h-1.md t-77 completed approved
    open_pr
    not_mergeable "human task" "t-77 (tasks/sub/h-1.md)" --reviewer codex
}

@test "a human task may change without being completed, or be completed on main already" {
    project
    branch plan/x
    task sub/h-1.md h-1 blocked human y
    open_pr
    mergeable --reviewer codex
    in_seed checkout -q main
    task sub/h-1.md h-1 completed human
    push_main "the human completed it"
    green_on "$(in_seed rev-parse main)"
    branch plan/x
    task sub/h-1.md h-1 completed human y
    open_pr
    mergeable --reviewer codex
}

@test "a changed task whose id or status can't be read stops with exit code 1" {
    project
    for text in 'id: h-1\nstatus: done' '"id": h-1\nstatus: completed' 'id: h-1\n"status": completed' 'title: x'; do
        branch plan/x
        printf -- '---\n%b\n---\n' "${text}" > "${SEED}/tasks/sub/h-1.md"
        open_pr
        unreadable "can't tell the id and status" --reviewer codex
    done
}

@test "condition review: a task must be completed and approved at the commit" {
    project
    for state in "in-review approved" "completed x" "pending x"; do
        branch task/t-1-do-it
        # shellcheck disable=SC2086 # status and tag
        task t-1.md t-1 ${state}
        open_pr
        not_mergeable review "task t-1" --reviewer codex
    done
    branch task/t-1-do-it
    in_seed rm -q tasks/t-1.md
    open_pr
    not_mergeable review "missing" --reviewer codex
}

@test "a task branch belongs to the task of main with the longest matching id" {
    project
    branch task/t-1-b-do-it
    task t-1.md t-1 completed approved
    open_pr
    not_mergeable review "task t-1-b is pending"
    # Removing the longer one doesn't hand the branch to the other.
    in_seed rm -q tasks/t-1-b.md
    open_pr
    not_mergeable review "task t-1-b is missing"
    for name in task/t-2-x task/t task/-x; do
        branch "${name}"
        task t-1.md t-1 completed approved
        open_pr
        not_mergeable review "main has no task"
    done
}

@test "a task id that exists twice stops with exit code 1" {
    project
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    task copy.md t-1 completed approved
    open_pr
    unreadable "more than one task t-1"
}

@test "a task that main has as completed needs a reviewer: its approval was for an earlier PR" {
    project
    branch task/t-9-again
    echo two > "${SEED}/src/a.txt"
    open_pr
    not_mergeable review "completed on main already"
    mergeable --reviewer codex
}

@test "plan and fix branches, and every PR by the login's own account, need --reviewer" {
    project
    for name in plan/x fix/x; do
        branch "${name}"
        open_pr
        not_mergeable review "--reviewer"
        mergeable --reviewer codex
    done
    task_pr
    pr_is '.author.login = "Human"'
    not_mergeable review "your own account"
    mergeable --reviewer "codex 5"
    assert_output_contains "Author: Human (your own account)"
}
