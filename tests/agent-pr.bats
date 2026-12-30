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
