#!/usr/bin/env bats
# scripts/agent-pr.sh: `just close-superseded`, and what all of its recipes share: the declared tier, the
# just recipes and the usage (spec 0001 §4.7, §5, §8; spec 0003 §4.3).

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load agent-pr-helper
    agent_pr_setup
}

# --- close-superseded ------------------------------------------------------------

@test "close-superseded: closes a PR that the task file names, pointing at the task's PR" {
    completed_task
    github_ready "$(open_pr)"
    for n in 12 '#12' 56; do
        : > "${STUB_GH_LOG}"
        run pr close-superseded t-1 "${n}"
        [ "${status}" -eq 0 ] || fail "${n}: ${output}"
        output="$(gh_call close)"
        assert_output_contains "pr close ${n#\#} -R acme/widgets"
        assert_output_contains "${URL}"
        assert_output_lacks "delete-branch"
    done
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "close-superseded: refuses numbers the task file does not name" {
    completed_task
    github_ready "$(open_pr)"
    # 1 and 5 are only prefixes, 2 a suffix, and #34 is another repository's.
    for n in 1 2 5 6 34 123 7; do
        run pr close-superseded t-1 "${n}"
        [ "${status}" -eq 1 ] || fail "accepted ${n}"
        assert_output_contains "does not name"
    done
    for n in "" abc 0 '-1' '12 13' '12|34'; do
        run pr close-superseded t-1 "${n}"
        [ "${status}" -eq 1 ] || fail "accepted '${n}'"
    done
    run pr close-superseded t-9 12
    [ "${status}" -eq 1 ]
    assert_nothing_published
}

@test "close-superseded: needs an open PR of the task that is not the one to close" {
    completed_task
    github_ready
    run pr close-superseded t-1 12
    [ "${status}" -eq 1 ]
    assert_output_contains "just publish t-1"
    stub_gh_reset
    github_ready "$(open_pr https://github.com/acme/widgets/pull/12)"
    run pr close-superseded t-1 12
    [ "${status}" -eq 1 ]
    git switch -q -c task/t-3-x
    run pr close-superseded t-1 56
    [ "${status}" -eq 1 ]
    assert_output_contains "not a branch of task t-1"
    assert_nothing_published
}

@test "close-superseded: without a token it prints the host command and exits 3" {
    completed_task
    run pr close-superseded t-1 12
    [ "${status}" -eq 3 ]
    assert_output_contains "    gh pr close 12 --comment"
    [ ! -s "${STUB_GH_LOG}" ]
}

# --- declared tier (spec 0003 §4.3) -----------------------------------------------

# declare <json>: the same as main_config, from the task branch and back.
declare_config() {
    git switch -q main
    main_config "$1"
    git switch -q "${BRANCH}"
}

# The commands a recipe printed for the host, from its stderr.
host_commands() { sed -n '/^Run on the host/,$p' <<<"${stderr}"; }

@test "tier 0: publish, pr-status and close-superseded ignore every token and print the commands of a run without one" {
    completed_task
    local calls=("publish t-1" "pr-status t-1" "close-superseded t-1 12") want=() i
    for i in "${!calls[@]}"; do
        # shellcheck disable=SC2086 # split on purpose
        run --separate-stderr pr ${calls[i]}
        [ "${status}" -eq 3 ]
        want[i]="$(host_commands)"
        [ -n "${want[i]}" ]
    done
    declare_config '{"github": {"tier": 0}}'
    github_ready "$(open_pr)"
    export GH_TOKEN=tok-env GITHUB_TOKEN=tok-env
    for i in "${!calls[@]}"; do
        # shellcheck disable=SC2086 # split on purpose
        run --separate-stderr pr ${calls[i]}
        [ "${status}" -eq 3 ] || fail "${calls[i]}: exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [ "$(host_commands)" = "${want[i]}" ] || fail "${calls[i]}:" "${stderr}" "--- expected:" "${want[i]}"
        [[ "${stderr}" == *"declares tier 0"* && "${stderr}" != *"no GH_TOKEN"* ]] || fail "${stderr}"
    done
    [ ! -s "${STUB_GH_LOG}" ]
    [ ! -s "${STUB_GIT_LOG}" ]
    [ ! -s "${GATE_LOG}" ]
}

@test "tier 1: publish and close-superseded stop at the tier, also with an SSH origin and without rulesets" {
    completed_task
    declare_config '{"github": {"tier": 1}}'
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond --rc 1 --stderr "gh: Upgrade to GitHub Pro (HTTP 403)" 'api *'
    stub_gh_respond '*' "$(open_pr)"
    for origin in https://github.com/acme/widgets.git git@github.com:acme/widgets.git; do
        git remote set-url origin "${origin}"
        run --separate-stderr pr publish t-1
        [ "${status}" -eq 3 ] || fail "${origin}: exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [[ "${stderr}" == *"declares tier 1"*"    git push -u origin ${BRANCH}"*"    gh pr create --draft"* ]] || fail "${stderr}"
        run --separate-stderr pr close-superseded t-1 12
        [ "${status}" -eq 3 ] || fail "${origin}: exit ${status}" "${stderr}"
        [[ "${stderr}" == *"declares tier 1"*"    gh pr close 12 --comment"* ]] || fail "${stderr}"
    done
    [ ! -s "${GATE_LOG}" ]
    [ ! -s "${STUB_GH_LOG}" ]
    assert_nothing_published
}

@test "tier 1: pr-status watches CI, then shows the comments and leaves only gh pr ready to the host" {
    published
    declare_config '{"github": {"tier": 1}}'
    stub_gh_respond 'pr view *comments*' '{"comments":[{"author":{"login":"acme"},"body":"please rename it","createdAt":"2026-01-02T00:00:00Z"}],"reviews":[]}'
    stub_gh_respond 'api *pulls/7/comments*' '[]'
    polls "$(view "${REQ}=PENDING")" "$(view "${REQ}=SUCCESS")"
    run --separate-stderr pr pr-status t-1
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${stderr}"
    [ -z "${output}" ] || fail "${output}"
    [ "$(poll_count)" -eq 2 ]
    [[ "${stderr}" == *"please rename it"*"CI is green"*"declares tier 1"* ]] || fail "${stderr}"
    [ "$(host_commands | tail -n +2)" = "    gh pr ready ${BRANCH}" ] || fail "${stderr}"
    assert_not_ready
}

@test "tier 1: pr-status ends with the usual envelope when nothing has to be marked ready" {
    published && no_comments
    declare_config '{"github": {"tier": 1}}'
    stub_gh_respond 'run view *' $'build\tstep\t2026-01-01T00:00:00Z ##[error]boom\n'
    polls "$(view draft=false "${REQ}=SUCCESS")" "$(view "${REQ}=FAILURE")" "$(view "${REQ}=SUCCESS")"
    run --separate-stderr pr pr-status t-1
    assert_result 0 "[CI:GREEN]"
    run --separate-stderr pr pr-status t-1
    assert_result 1 "[CI:RED]"
    [[ "${stderr}" == *"boom"* ]] || fail "${stderr}"
    declare_config '{"github": {"tier": 1}, "pr": {"ready_on_green": false}}'
    run --separate-stderr pr pr-status t-1
    assert_result 0 "[CI:GREEN]"
    [[ "${stderr}" == *"stays a draft"* ]] || fail "${stderr}"
    assert_not_ready
}

@test "tier 1: pr-status leaves watching to the host when the plan has no rulesets, and is never green" {
    completed_task
    export AGENT_PR_POLL_SECONDS=0
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond --rc 1 --stderr "gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)" 'api *rules/branches/main*'
    stub_gh_respond 'api repos/acme/widgets --jq .private' true
    stub_gh_respond 'pr list *' "$(open_pr)"
    polls "$(view Lint=SUCCESS)"
    declare_config '{"github": {"tier": 1}}'
    run --separate-stderr pr pr-status t-1
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${stderr}"
    [ -z "${output}" ]
    [ "$(host_commands | tail -n +2)" = "    gh pr checks ${BRANCH} --watch && gh pr ready ${BRANCH}" ] || fail "${stderr}"
    declare_config '{"github": {"tier": 1}, "pr": {"ready_on_green": false}}'
    run --separate-stderr pr pr-status t-1
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${stderr}"
    [ "$(host_commands | tail -n +2)" = "    gh pr checks ${BRANCH} --watch" ] || fail "${stderr}"
    # Any other failure to read the rules stays an error.
    stub_gh_reset
    stub_gh_respond --rc 1 --stderr "gh: API rate limit exceeded (HTTP 403)" 'api *rules/branches/main*'
    stub_gh_respond 'api repos/acme/widgets --jq .private' true
    run --separate-stderr pr pr-status t-1
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
}

@test "tier: a branch that raises it in its own copy still can't publish" {
    main_config '{"github": {"tier": 1}}'
    completed_task
    printf '{"github": {"tier": 2}}\n' > .agenticwork.json
    commit_all "raise the tier"
    github_ready
    run pr publish t-1
    [ "${status}" -eq 3 ] || fail "${output}"
    assert_output_contains "declares tier 1"
    assert_nothing_published
}

# --- recipes and usage -----------------------------------------------------------

@test "just recipes: pass arguments, stdout and exit codes through" {
    rm "${STUB_GH_DIR}/bin/just"
    hash -r
    command -v just >/dev/null || skip "just not installed"
    mkdir -p scripts
    # The real gate cannot run in this fixture.
    { grep -v '^check:' "${REPO_ROOT}/justfile"; printf '\ncheck:\n    @echo gate ran\n'; } \
        | sed '/^# Fails loudly until/,/All verification checks passed/d' > justfile
    cp "${REPO_ROOT}"/scripts/{agent-*,task-workflow}.sh scripts/
    commit_all "recipes"
    git update-ref refs/remotes/origin/main HEAD
    completed_task
    github_ready "$(open_pr)"
    run --separate-stderr just publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "[PR:OPENED] task=t-1 branch=${BRANCH} pr=${URL}" ] || fail "${output}"
    [[ "${stderr}" == *"gate ran"* ]] || fail "${stderr}"
    run just close-superseded t-1 12
    [ "${status}" -eq 0 ] || fail "${output}"
    no_comments
    stub_gh_respond 'pr ready *'
    polls "$(view "${REQ}=SUCCESS")"
    run --separate-stderr just pr-status t-1
    assert_result 0 "[CI:GREEN]"
    run --separate-stderr just pr-status t-1 0
    [ "${status}" -eq 1 ]
    rm .env
    run just close-superseded t-1 12
    [ "${status}" -eq 3 ] || fail "${output}"
    run --separate-stderr just reopen t-1 "it's \"red\" \$(date)"
    [ "${status}" -eq 3 ] || fail "${stderr}"
    [ "${output}" = "[TASK:REOPENED] task=t-1 next_round=2" ] || fail "${output}"
    grep -qF "it's \"red\" \$(date)" tasks/grp/.worklogs/t-1.md
    git switch -q main
    run just publish
    [ "${status}" -eq 1 ]
}

@test "usage: unknown commands and wrong argument counts fail" {
    for args in "" "nope" "publish a b" "pr-status a 1 2" "close-superseded" "close-superseded t-1" "close-superseded t-1 12 x"; do
        # shellcheck disable=SC2086 # split on purpose
        run pr ${args}
        [ "${status}" -eq 1 ] || fail "'${args}': ${output}"
        assert_output_contains "usage"
    done
}

# --- a branch from before a merge that added a setting (tpl-075) ------------------

# main gets the scripts, then a merge adds pr.new_key with a reader that knows it. The task branch, in its
# own worktree $WT, is older; the main checkout is not synced yet, but origin/main is known.
older_branch() {
    mkdir -p scripts
    cp "${REPO_ROOT}"/scripts/agent-*.sh scripts/
    commit_all "scripts"
    completed_task
    git switch -q main
    old="$(git rev-parse main)"
    teach_reader scripts/agent-config.sh
    main_config '{"pr": {"new_key": true, "ci_timeout_minutes": 7}}'
    "${STUB_GIT_REAL}" push -q "${BARE}" main
    git reset -q --hard "${old}"
    WT="${BATS_TEST_TMPDIR}/work tree"
    git worktree add -q "${WT}" "${BRANCH}"
    printf 'GH_TOKEN=tok-pr\n' > .env
    # The stub stands in for `just` and its gate; the way out calls the real sync.
    sed -i '2a [ "$1" != sync-main ] || exec bash scripts/agent-flow.sh sync-main' "${STUB_GH_DIR}/bin/just"
    stub_git_fetch_setup
    cd "${WT}" || return 1
}

# assert_way_out <text>: the last run stopped with the reader's error, changed nothing, and offers the main
# checkout's copy of the scripts, called with <text>.
assert_way_out() {
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}" "${stderr}"
    [ -z "${output}" ] || fail "${output}"
    [[ "${stderr}" == *'"pr.new_key": unknown key'* ]] || fail "${stderr}"
    [ "$(way_out "${stderr}")" = "(cd ${R} && just sync-main)"$'\n'"bash ${R}/scripts/agent-pr.sh $1" ] || fail "${stderr}"
    [ ! -s "${STUB_GH_LOG}" ] || fail "called gh:" "$(cat "${STUB_GH_LOG}")"
    [ ! -s "${STUB_GIT_LOG}" ] || fail "pushed"
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ -z "$(git status --porcelain)" ]
}

@test "older branch: pr-status names the newer scripts on main, and its way out watches the PR" {
    older_branch
    head="$(git rev-parse HEAD)"
    run --separate-stderr bash scripts/agent-pr.sh pr-status t-1 ''
    assert_way_out "pr-status t-1 ''"
    export AGENT_PR_POLL_SECONDS=0
    published_responses
    polls "$(view "${REQ}=SUCCESS")"
    run --separate-stderr bash -c "$(way_out "${stderr}")"
    assert_result 0 "[CI:GREEN] task=t-1"
    [[ "${stderr}" == *"for up to 7 minutes"* ]] || fail "${stderr}"
}

@test "older branch: publish names the newer scripts on main, and its way out opens the PR" {
    older_branch
    head="$(git rev-parse HEAD)"
    run --separate-stderr bash scripts/agent-pr.sh publish t-1
    assert_way_out "publish t-1"
    [ ! -s "${GATE_LOG}" ]
    github_ready
    run --separate-stderr bash -c "$(way_out "${stderr}")"
    assert_result 0 "[PR:OPENED] task=t-1"
    [ "$(pushed "${BRANCH}")" = "${head}" ]
}

@test "older branch: when main is checked out nowhere, the way out copies the scripts of main" {
    older_branch
    git -C "${R}" switch -q -c human/work
    head="$(git rev-parse HEAD)"
    run --separate-stderr bash scripts/agent-pr.sh pr-status t-1
    [ "${status}" -eq 1 ] || fail "${stderr}"
    export AGENT_PR_POLL_SECONDS=0
    published_responses
    polls "$(view "${REQ}=SUCCESS")"
    run --separate-stderr bash -c "$(way_out "${stderr}")"
    assert_result 0 "[CI:GREEN] task=t-1"
    [ "$(git -C "${R}" symbolic-ref --short HEAD)" = human/work ]
}

@test "older branch: a local main at the old settings never lets publish, pr-status or close-superseded go on" {
    older_branch
    [ "$(git -C "${R}" rev-parse main)" = "${old}" ]
    github_ready
    for args in "publish t-1" "pr-status t-1 5" "close-superseded t-1 12"; do
        # shellcheck disable=SC2086 # split on purpose
        run bash scripts/agent-pr.sh ${args}
        [ "${status}" -eq 1 ] || fail "${args}: exit ${status}" "${output}"
        assert_output_contains '"pr.new_key": unknown key'
        assert_nothing_published
        [ ! -s "${STUB_GH_LOG}" ] || fail "${args}: called gh:" "$(cat "${STUB_GH_LOG}")"
    done
}
