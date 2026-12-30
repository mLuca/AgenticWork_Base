# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2154 # literal backticks; variables for the test files; $status and $output are bats'
# Shared setup and helpers of the agent-pr*.bats files, which test scripts/agent-pr.sh. In setup():
#
#     load test_helper
#     load agent-pr-helper
#     agent_pr_setup
#
# Pushes land in a local bare origin; `gh` is the stub from stub-gh.bash and the gate (`just`) is
# stubbed as well.

agent_pr_setup() {
    command -v taskmd >/dev/null || skip "taskmd not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GIT_ASKPASS SSH_ASKPASS

    # `just` stub: records its arguments and what was already pushed. The gate runs $STUB_GATE_HOOK, if
    # set, and exits with $STUB_GATE_RC; validate-tasks exits with $STUB_VALIDATE_RC.
    GATE_LOG="${BATS_TEST_TMPDIR}/gate.log"
    export GATE_LOG
    cat > "${STUB_GH_DIR}/bin/just" <<'STUB'
#!/usr/bin/env bash
printf '%s pushes=%s\n' "$*" "$(wc -l < "${STUB_GIT_LOG}")" >> "${GATE_LOG}"
[ "$1" != validate-tasks ] || exit "${STUB_VALIDATE_RC:-0}"
echo "gate output"
[ -z "${STUB_GATE_HOOK:-}" ] || eval "${STUB_GATE_HOOK}" >&2
exit "${STUB_GATE_RC:-0}"
STUB
    chmod +x "${STUB_GH_DIR}/bin/just"

    BARE="${BATS_TEST_TMPDIR}/remote.git"
    git init -q --bare -b main "${BARE}"
    R="${BATS_TEST_TMPDIR}/repo"
    git_init "${R}"
    cd "${R}" || return 1
    git remote add origin https://github.com/acme/widgets.git
    mkdir -p tasks/grp/.worklogs docs/specs src
    printf '.env\n' > .gitignore
    printf 'dir: ./tasks\nworklogs: true\n' > .taskmd.yaml
    printf '# Template\n' > docs/specs/0000-template.md
    printf '# Spec\n' > docs/specs/0007-widgets.md
    printf 'v1\n' > src/a.txt
    task_md pending > tasks/grp/t-1-one.md
    commit_all "init"
    git push -q "${BARE}" main
    git update-ref refs/remotes/origin/main main
    stub_git_push_setup "${BARE}"

    BRANCH=task/t-1-one
    URL=https://github.com/acme/widgets/pull/7
    RULES='[{"type":"pull_request"},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Completed tasks carry the approved tag"}]}}]'
}

pr() { bash "${REPO_ROOT}/scripts/agent-pr.sh" "$@"; }

# task_md <status> [<tags>] -> the file of task t-1
task_md() {
    printf -- '---\nid: "t-1"\ntitle: "Add the \\"first\\" widget, it'"'"'s new"\nstatus: %s\npriority: high\ndependencies: []\ntouches: []\ntags: [%s]\n---\n\n# Task\n\nSee `docs/specs/0000-template.md` and `docs/specs/0007-widgets.md` §2. Replaces #12, not other/repo#34.\nAlso https://github.com/acme/widgets/pull/56.\n' "$1" "${2:-}"
}

# main_config <json>: main, here and as last synced, gets this .agenticwork.json. Call it on main.
main_config() {
    printf '%s\n' "$1" > .agenticwork.json
    commit_all "config"
    git update-ref refs/remotes/origin/main HEAD
}

# A task branch as `just record-verdict t-1 complete` leaves it.
completed_task() {
    git switch -q -c "${BRANCH}"
    printf 'v2\n' > src/a.txt
    commit_all "feat: the code"
    task_md completed approved > tasks/grp/t-1-one.md
    cat > tasks/grp/.worklogs/t-1.md <<'LOG'
## 2026-01-01T00:00:00Z

Worker (Round 1/3): branch=x. Handed off to Reviewer.

## 2026-01-01T00:01:00Z

Reviewer (Round 1/3): CHANGES_REQUESTED — 1) fix the ümlaut

## 2026-01-01T00:02:00Z

Reviewer (Round 2/3): APPROVED — all good
LOG
    commit_all "chore: complete"
}

# What `gh pr edit` answers to a classic token without read:org, whatever it is asked to edit: it also
# reads the organization of the PR's requested team reviewers.
READ_ORG_ERROR="GraphQL: Your token has not been granted the required scopes to execute this query. The 'login' field requires one of the following scopes: ['read:org']"

# GitHub accepts everything the token's scope allows: protected main, no open PR, creating and changing one.
github_ready() {
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond 'api *repos/acme/widgets/rules/branches/main*' "${RULES}"
    stub_gh_respond 'pr list *' "${1:-[]}"
    stub_gh_respond 'pr create *' "${URL}"
    stub_gh_respond --rc 1 --stderr "${READ_ORG_ERROR}" 'pr edit *'
    stub_gh_respond 'api -X PATCH repos/acme/widgets/pulls/7 *'
    stub_gh_respond 'pr close *'
}

open_pr() { printf '[{"url":"%s","isCrossRepository":false}]' "${1:-${URL}}"; }

# The arguments of the logged `gh pr <create|close>` call, or of the one that refreshes the body
# (`refresh`), with real newlines again.
gh_call() {
    local call="pr $1 "
    [ "$1" != refresh ] || call="api -X PATCH "
    grep "^token=[a-z]* ${call}" "${STUB_GH_LOG}" | sed 's/\\n/\n/g'
}

# assert_gates <file>...: the created PR lists exactly these files under Gate changes.
assert_gates() {
    local got want
    got="$(gh_call create | sed -n '/^## Gate changes/,/^## /p' | grep '^- ' | sort)"
    want="$(printf -- '- `%s`\n' "$@" | sort)"
    [ "${got}" = "${want}" ] || fail "expected:" "${want}" "--- got:" "${got}"
}

# change <file>...: write each file and commit them.
change() {
    local f
    for f in "$@"; do
        mkdir -p "$(dirname "${f}")"
        printf 'changed %s\n' "${f}" > "${f}"
    done
    commit_all "change"
}

pushed() { git -C "${BARE}" rev-parse --verify --quiet "refs/heads/$1"; }

assert_nothing_published() {
    [ ! -s "${STUB_GIT_LOG}" ] || fail "pushed:" "$(cat "${STUB_GIT_LOG}")"
    run grep -E 'pr (create|edit|close)|PATCH' "${STUB_GH_LOG}"
    [ "${status}" -ne 0 ] || fail "called gh: ${output}"
}

# --- pr-status -------------------------------------------------------------------

REQ="Completed tasks carry the approved tag" # the check that $RULES requires

# view [head=<sha>] [mergeable=<x>] [draft=<bool>] [state=<x>] [<check>=<result>[@<run>[@<time>]]]...
# -> the answer of `gh pr view` for the poll. Defaults: the local HEAD, MERGEABLE, a draft, OPEN, run 100.
view() {
    local head mergeable=MERGEABLE draft=true state=OPEN arg value checks="[]"
    head="$(git rev-parse HEAD)"
    for arg in "$@"; do
        value="${arg#*=}"
        case "${arg}" in
            head=*) head="${value}" ;;
            mergeable=*) mergeable="${value}" ;;
            draft=*) draft="${value}" ;;
            state=*) state="${value}" ;;
            *) checks="$(jq -c --arg n "${arg%%=*}" --arg v "${value}" '
                ($v | split("@")) as $p | . + [
                    if $p[0] | startswith("STATUS_") then
                        {__typename: "StatusContext", context: $n, state: $p[0][7:], targetUrl: "https://ci.example/x"}
                    else
                        {__typename: "CheckRun", name: $n, workflowName: "CI", startedAt: ($p[2] // "2026-01-01T00:00:00Z"),
                         status: (if $p[0] == "PENDING" then "IN_PROGRESS" else "COMPLETED" end),
                         conclusion: (if $p[0] == "PENDING" then "" else $p[0] end),
                         detailsUrl: (if $p[1] == "ext" then "https://ci.example/x" else "https://github.com/acme/widgets/actions/runs/\($p[1] // "100")/job/9" end)}
                    end]' <<<"${checks}")" ;;
        esac
    done
    jq -nc --arg h "${head}" --arg m "${mergeable}" --argjson d "${draft}" --arg s "${state}" --arg u "${URL}" --argjson c "${checks}" \
        '{headRefOid: $h, mergeable: $m, isDraft: $d, state: $s, url: $u, statusCheckRollup: $c}'
}

VIEW_CALL='pr view *headRefOid*'
# polls <view>...: the answers of successive polls; the last one repeats.
polls() {
    while [ "$#" -gt 1 ]; do stub_gh_respond --once "${VIEW_CALL}" "$1"; shift; done
    stub_gh_respond "${VIEW_CALL}" "$1"
}

# A published task: token, protected main, an open PR, no comments.
published() {
    completed_task
    export AGENT_PR_POLL_SECONDS=0 TMPDIR="${BATS_TEST_TMPDIR}" # saved logs
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond 'api *rules/branches/main*' "${RULES}"
    stub_gh_respond 'pr list *' "$(open_pr)"
    stub_gh_respond 'pr ready *'
}
# The same responses again after stub_gh_reset.
published_responses() {
    stub_gh_respond 'api *rules/branches/main*' "${RULES}"
    stub_gh_respond 'pr list *' "$(open_pr)"
    stub_gh_respond 'pr ready *'
    no_comments
}
no_comments() {
    stub_gh_respond 'pr view *comments*' '{"comments":[],"reviews":[]}'
    stub_gh_respond 'api *pulls/7/comments*' '[]'
}

poll_count() { grep -c 'pr view .*headRefOid' "${STUB_GH_LOG}"; }
assert_not_ready() { ! grep -q 'pr ready' "${STUB_GH_LOG}" || fail "the PR was marked ready"; }

# assert_result <exit code> <envelope prefix>: one line on stdout.
assert_result() {
    [ "${status}" -eq "$1" ] || fail "exit ${status}" "${output}" "${stderr}"
    [ "$(wc -l <<<"${output}")" -eq 1 ] || fail "${output}"
    [[ "${output}" == "$2"* ]] || fail "expected '$2', got '${output}'" "${stderr}"
}
