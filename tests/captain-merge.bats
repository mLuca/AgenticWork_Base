#!/usr/bin/env bats
# scripts/captain.sh merge (spec 0004 §4.5; ADR-0015)
# shellcheck disable=SC2153 # FIRST and SECOND come from captain-helper.bash

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
}

# --- merge -----------------------------------------------------------------------------

# merge_project [<gate path>...]: a project whose fake GitHub also takes reviews, dismissals and merges. It keeps the
# reviews in reviews.json and the PR in pr.json, and writes each call to writes.log. write.sh gets the arguments of gh.
# Hooks: on-<name> runs before the call has an effect, on-<name>-done after it.
merge_project() {
    project "$@"
    echo '[]' > "${HUB}/reviews.json"
    : > "${HUB}/writes.log"
    printf '#!/bin/sh\necho "$*" >> "${HUB}/sleeps"\n' > "${STUB_GH_DIR}/bin/sleep"
    chmod +x "${STUB_GH_DIR}/bin/sleep"
    cat > "${HUB}/write.sh" <<'STUB'
set -euo pipefail
hook() { [ ! -e "${HUB}/on-$1" ] || . "${HUB}/on-$1"; }
change() { "${REAL_JQ}" "${@:2}" "${HUB}/$1" > "${HUB}/$1.new" && mv "${HUB}/$1.new" "${HUB}/$1"; }
pr() { "${REAL_JQ}" -r "$1" "${HUB}/pr.json"; }
case "$1 $2 $3" in
    "api --method POST")
        echo review >> "${HUB}/writes.log"
        printf '%s\n' "${@:4}" > "${HUB}/review-args"
        shift 4
        commit="" event="" filter=.
        while [ "$#" -gt 0 ]; do
            case "$1 $2" in
                "-f commit_id="*) commit="${2#*=}" ;;
                "-f event="*) event="${2#*=}" ;;
                "-F body=@-") cat > "${HUB}/body" ;;
                "--jq "*) filter="$2" ;;
                *) echo "fake gh: unknown field $1 $2" >&2; exit 99 ;;
            esac
            shift 2
        done
        hook review
        case "${event}" in APPROVE) state=APPROVED ;; COMMENT) state=COMMENTED ;; *) echo "fake gh: event ${event}" >&2; exit 99 ;; esac
        if [ "${state}" = APPROVED ] && [ "$(pr .author.login)" = human ]; then
            echo "gh: Can not approve your own pull request (HTTP 422)" >&2
            exit 1
        fi
        change reviews.json --arg commit "${commit}" --arg state "${state}" --rawfile body "${HUB}/body" \
            '. + [{id: (700 + length), user: {login: "Human"}, state: $state, commit_id: $commit, body: $body}]'
        answer="$("${REAL_JQ}" -r ".[-1] | ${filter}" "${HUB}/reviews.json")"
        hook review-done
        echo "${answer}"
        ;;
    "api --method PUT")
        id="${4#*/reviews/}"
        id="${id%/dismissals}"
        echo "dismiss ${id}" >> "${HUB}/writes.log"
        printf '%s\n' "${@:5}" > "${HUB}/dismiss-args"
        hook dismiss
        if [ "$("${REAL_JQ}" -r --argjson id "${id}" '.[] | select(.id == $id) | .state' "${HUB}/reviews.json")" != APPROVED ]; then
            echo "gh: Can not dismiss a dismissed pull request review (HTTP 422)" >&2
            exit 1
        fi
        change reviews.json --argjson id "${id}" 'map(if .id == $id then .state = "DISMISSED" else . end)'
        hook dismiss-done
        ;;
    "pr merge 5")
        echo "merge ${*:4}" >> "${HUB}/writes.log"
        [ "${GH_PROMPT_DISABLED:-}" = 1 ] || { echo "fake gh: it could ask something" >&2; exit 99; }
        wanted="${*:4}"
        wanted="${wanted#*--match-head-commit }"
        hook merge
        [ "$(pr .state)" = OPEN ] || { echo "! Pull request acme/widgets#5 was already merged" >&2; exit 0; }
        lag="$(cat "${HUB}/lag" 2>/dev/null || echo 0)"
        approved="$("${REAL_JQ}" --arg head "$(pr .headRefOid)" 'any(.[]; .state == "APPROVED" and .commit_id == $head)' "${HUB}/reviews.json")"
        case " $* " in
            *" --admin "*) ;;
            *)
                if [ "${approved}" != true ] || [ "${lag}" -gt 0 ]; then
                    echo $((lag - 1)) > "${HUB}/lag"
                    echo "X Pull request acme/widgets#5 is not mergeable: the base branch policy prohibits the merge." >&2
                    echo "To have the pull request merged after all the requirements have been met, add the \`--auto\` flag." >&2
                    echo "To use administrator privileges to immediately merge the pull request, add the \`--admin\` flag." >&2
                    exit 1
                fi
                ;;
        esac
        [ "${wanted%% *}" = "$(pr .headRefOid)" ] || { echo "GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)" >&2; exit 1; }
        change pr.json '.state = "MERGED"'
        hook merge-done
        ;;
    *) echo "fake gh: no route for $*" >&2; exit 99 ;;
esac
STUB
}
# on <hook> <line>...: what happens at this moment
on() {
    local name="$1"
    shift
    printf '%s\n' "$@" > "${HUB}/on-${name}"
}
# fresh_pr: PR 5 is open at SHA again, without reviews and hooks
fresh_pr() {
    rm -f "${HUB}"/on-* "${HUB}/lag" "${HUB}/again" "${HUB}/late" "${HUB}/asked"
    echo '[]' > "${HUB}/reviews.json"
    : > "${HUB}/writes.log"
    pr_is ".state = \"OPEN\" | .headRefOid = \"${SHA}\""
}
# a push by an agent: GitHub dismisses the approvals, unless the ruleset has just been changed
PUSH='"${REAL_JQ}" ".headRefOid = \"$(printf "%040d" 7)\"" "${HUB}/pr.json" > "${HUB}/p" && mv "${HUB}/p" "${HUB}/pr.json"'
VOID='"${REAL_JQ}" "map(.state = \"DISMISSED\")" "${HUB}/reviews.json" > "${HUB}/r" && mv "${HUB}/r" "${HUB}/reviews.json"'
# own_pr: PR 5 is by the login's own account, on a plan branch
own_pr() {
    branch plan/next
    echo two > "${SEED}/src/a.txt"
    open_pr
    pr_is '.author.login = "human"'
}

merge() { captain merge 5 "${SHA}" --key "${KEY}" --review "Looks right." "$@"; }
# merge_exits <code> [<option>...]: sets output and stderr. The PID of the script is in $HUB/pid.
merge_exits() {
    local code="$1"
    shift
    # shellcheck disable=SC2016 # for the inner bash
    run --separate-stderr bash -c 'echo $$ > "${HUB}/pid"; exec bash "$@"' _ "${CLONE}/scripts/captain.sh" \
        merge 5 "${SHA}" --key "${KEY}" --review "Looks right." "$@"
    [ "${status}" -eq "${code}" ] || fail "expected exit ${code}, got ${status}" "${output}" "${stderr}"
    says_not "hint:"
    says_not "gh event listen"
}
says() { case "${stderr}" in *"$1"*) ;; *) fail "expected on stderr: $1" "${stderr}" ;; esac; }
says_not() { case "${stderr}" in *"$1"*) fail "not expected on stderr: $1" "${stderr}" ;; esac; }
assert_merged() { [ "$("${REAL_JQ}" -r .state "${HUB}/pr.json")" = MERGED ] || fail "not merged" "${stderr}"; }
assert_not_merged() { [ "$("${REAL_JQ}" -r .state "${HUB}/pr.json")" != MERGED ] || fail "merged" "${stderr}"; }
assert_no_approval() {
    [ "$("${REAL_JQ}" 'any(.[]; .state == "APPROVED")' "${HUB}/reviews.json")" = false ] || fail "a valid approval is left" "${stderr}"
}
assert_writes() { [ "$(cat "${HUB}/writes.log")" = "$1" ] || fail "writes:" "$(cat "${HUB}/writes.log")"; }

@test "merge approves an agent's PR at the checked commit, and merges that commit without the bypass" {
    merge_project
    task_pr
    merge_exits 0
    [ "${output}" = "PR #5 (task/t-1-do-it) is merged at ${SHA}." ] || fail "${output}"
    assert_merged
    assert_writes "review
merge -R acme/widgets --merge --match-head-commit ${SHA}"
    [ "$("${REAL_JQ}" -r '.[] | "\(.state) \(.commit_id)"' "${HUB}/reviews.json")" = "APPROVED ${SHA}" ]
    # The PR is read once for the decision, and once afterwards for the result.
    [ "$(grep -c '^pr view' "${CALLS}")" -eq 2 ] || fail "$(cat "${CALLS}")"
    [ -z "$(git -C "${CLONE}" status --porcelain)" ]
}

@test "merge leaves a comment on a PR by the login's own account, and only that uses the bypass" {
    merge_project
    own_pr
    merge_exits 0 --reviewer agy
    assert_merged
    assert_writes "review
merge -R acme/widgets --merge --match-head-commit ${SHA} --admin"
    [ "$("${REAL_JQ}" -r '.[] | "\(.state) \(.commit_id)"' "${HUB}/reviews.json")" = "COMMENTED ${SHA}" ]
}

@test "merge uses the method that main allows" {
    merge_project
    task_pr
    "${REAL_JQ}" '.mergeCommitAllowed = false' "${HUB}/repo.json" > "${HUB}/r" && mv "${HUB}/r" "${HUB}/repo.json"
    merge_exits 0
    assert_writes "review
merge -R acme/widgets --squash --match-head-commit ${SHA}"
}

@test "merge writes nothing if a condition doesn't hold" {
    merge_project
    refuses() { # <condition>
        merge_exits 2
        says "may not be merged ($1)"
        assert_writes ""
        assert_only_reads
    }
    task_pr
    for change in 'state:.state = "CLOSED"' 'draft:.isDraft = true' 'base:.baseRefName = "dev"' 'fork:.isCrossRepository = true' \
        'branch:.headRefName = "x"' 'head:.headRefOid = "0000000000000000000000000000000000000000"' 'mergeable:.mergeable = "CONFLICTING"'; do
        cp "${HUB}/pr.json" "${HUB}/pr.old"
        pr_is "${change#*:}"
        refuses "${change%%:*}"
        mv "${HUB}/pr.old" "${HUB}/pr.json"
    done
    run_of "${FIRST}" failure | runs_on "${SHA}"
    refuses checks
    green_on "${SHA}"
    run_of "${FIRST}" failure | runs_on "$(in_seed rev-parse main)"
    refuses main
    green_on "$(in_seed rev-parse main)"
    cp "${HUB}/rules.json" "${HUB}/rules.old"
    "${REAL_JQ}" 'map(select(.type != "pull_request"))' "${HUB}/rules.old" > "${HUB}/rules.json"
    refuses "approval rule"
    mv "${HUB}/rules.old" "${HUB}/rules.json"
    echo '{"viewerPermission":"WRITE"}' > "${HUB}/repo.json"
    refuses login
    echo '{"viewerPermission":"ADMIN","mergeCommitAllowed":false,"squashMergeAllowed":false,"rebaseMergeAllowed":false}' > "${HUB}/repo.json"
    refuses "merge method"
    echo '{"viewerPermission":"ADMIN","mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":true}' > "${HUB}/repo.json"
    good="${KEY}"
    KEY="$(printf '%032d' 1)"
    refuses run
    KEY="${good}"
    branch fix/x
    echo x > "${SEED}/AGENTS.md"
    open_pr
    refuses "protected files"
    branch fix/y
    task sub/h-1.md h-1 completed human
    open_pr
    refuses "human task"
    branch fix/z
    open_pr
    refuses review
}

@test "a merge queue on main is refused: gh would turn on auto-merge there" {
    merge_project
    task_pr
    "${REAL_JQ}" '. + [{type: "merge_queue", parameters: {}}]' "${HUB}/rules.json" > "${HUB}/r" && mv "${HUB}/r" "${HUB}/rules.json"
    merge_exits 2
    says "(merge queue)"
    assert_writes ""
}

@test "merge refuses unusable arguments and an empty --review before anything is called" {
    merge_project
    task_pr
    : > "${CALLS}"
    refused "--review" captain merge 5 "${SHA}" --key "${KEY}"
    for text in "" " " $'\n\t '; do
        refused "--review" captain merge 5 "${SHA}" --key "${KEY}" --review "${text}"
    done
    refused "--review needs a value" captain merge 5 "${SHA}" --key "${KEY}" --review
    refused "merge needs --key" captain merge 5 "${SHA}" --review x
    refused "plain number" captain merge x "${SHA}" --key "${KEY}" --review x
    refused "full ID" captain merge 5 "${SHA:0:12}" --key "${KEY}" --review x
    refused "merge takes one PR" captain merge 5 "${SHA}" more --key "${KEY}" --review x
    refused "unknown option: --admin" captain merge 5 "${SHA}" --key "${KEY}" --review x --admin
    refused "unknown option: --review" check_pr --review x
    assert_no_gh
}

@test "the whole review text, with --review as it was given" {
    merge_project src
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    mkdir -p "${SEED}/src/@agents"
    # shellcheck disable=SC2016 # the backticks belong to the names
    touch "${SEED}/src/@agents/<b>" "${SEED}/src/a\`\`b" "${SEED}/src/\`x" "${SEED}/src/"$'two\nlines'
    open_pr
    # shellcheck disable=SC2016 # no expansion is the point
    text=$'It\'s "fine": $HOME `id` $(id) \\n \\ %s @file\n\n```\n<!-- open\n'
    captain merge 5 "${SHA}" --key "${KEY}" --reviewer 'agy @x' --repairs-main --review "${text}" 2>"${HUB}/err" || fail "$(cat "${HUB}/err")"
    # shellcheck disable=SC2016 # the backticks are Markdown
    printf '%s' '**A Captain wrote this review, not the human whose account it is shown under.** A Captain is a host assistant that the human has asked to do the work named as the scope below (ADR-0015, ADR-0016).

- Reviewed commit: '"${SHA}"'
- Also reviewed by: `agy @x`, as the Captain states
- Scope of the run: `spec 0002 Phase 2`
- Failed checks of main were not considered, because this PR is meant to repair main.
- Gate changes:
  - `src/@agents/<b>`
  - `` src/`x ``
  - ``` src/a``b ```
  - `src/two?lines`

---

'"${text}" > "${HUB}/expected"
    cmp "${HUB}/expected" "${HUB}/body" || fail "$(diff "${HUB}/expected" "${HUB}/body")"
}

@test "without --reviewer the review names the task's Reviewer, and says that there are no gate changes" {
    merge_project
    task_pr
    merge_exits 0
    run cat "${HUB}/body"
    # shellcheck disable=SC2016 # the backticks are Markdown
    assert_output_contains '
- Also reviewed by: the Reviewer of the task, whose verdict is the tag `approved` at this commit
- Scope of the run: `spec 0002 Phase 2`
- Gate changes: none

---

Looks right.'
}

@test "the run key gets to GitHub nowhere, also not in --review or --reviewer" {
    merge_project
    task_pr
    merge_exits 1 --review "my key is ${KEY}."
    says "key of the run"
    says_not "${KEY}"
    assert_writes ""
    merge_exits 1 --reviewer "agy ${KEY}"
    says_not "${KEY}"
    assert_writes ""
    merge_exits 0
    run grep -rF "${KEY}" "${CALLS}" "${HUB}/body" "${HUB}/review-args" "${HUB}/writes.log"
    [ -z "${output}" ] || fail "${output}"
}

@test "a head that moves before the review, or between review and merge: no merge, no approval left" {
    merge_project
    task_pr
    for moment in review review-done merge; do
        for dismissed in "${VOID}" ":"; do
            fresh_pr
            on "${moment}" "${PUSH}" "${dismissed}"
            merge_exits 2
            says "was not merged"
            says_not "--admin"
            says_not "--auto"
            says_not "HTTP 422"
            [ -z "${output}" ] || fail "${output}"
            assert_not_merged
            assert_no_approval
        done
    done
}

@test "a failed merge without the bypass is never repeated with it, and gives gh's reason" {
    merge_project
    task_pr
    on merge 'echo "GraphQL: Required status check \"x\" is failing. (mergePullRequest)" >&2; exit 1'
    merge_exits 2
    says 'Required status check "x" is failing.'
    says "approval is withdrawn"
    assert_no_approval
    assert_writes "review
merge -R acme/widgets --merge --match-head-commit ${SHA}
dismiss 700"
}

@test "a failed merge of an own PR leaves nothing to withdraw" {
    merge_project
    own_pr
    on merge 'echo "GraphQL: 2 of 2 required status checks are expected. (mergePullRequest)" >&2; exit 1'
    merge_exits 2 --reviewer agy
    says "required status checks are expected"
    says_not "withdrawn"
    assert_writes "review
merge -R acme/widgets --merge --match-head-commit ${SHA} --admin"
}

@test "gh's hints are left out of a reason, but nothing else is, and a reason is never empty" {
    merge_project
    task_pr
    # The fake gh puts a hint before and after this. The indented line belongs to the error.
    on merge 'printf "GraphQL: first line\n  second line\nhint: x\n  more\nlast line\n" >&2; exit 1'
    merge_exits 2
    says "PR #5 was not merged: GraphQL: first line
  second line
last line
"
    # Only hints: better those than no reason at all.
    fresh_pr
    printf 'hint: this is all\n' > "${HUB}/hint"
    on merge 'exit 1'
    run --separate-stderr merge
    [ "${status}" -eq 2 ] || fail "${stderr}"
    says "was not merged: hint: this is all"
    fresh_pr
    : > "${HUB}/hint"
    on merge 'exit 1'
    merge_exits 2
    says "was not merged: gh gave no reason."
}

@test "an approval that doesn't count yet: a few more tries with the same commit, then it is withdrawn" {
    merge_project
    task_pr
    echo 2 > "${HUB}/lag"
    merge_exits 0
    line="merge -R acme/widgets --merge --match-head-commit ${SHA}"
    assert_writes "review
${line}
${line}
${line}"

    pr_is '.state = "OPEN"'
    echo '[]' > "${HUB}/reviews.json"
    : > "${HUB}/writes.log"
    echo 99 > "${HUB}/lag"
    merge_exits 2
    says "the base branch policy prohibits the merge"
    says_not "--admin"
    says_not "--auto"
    assert_no_approval
    [ "$(grep -c ^merge "${HUB}/writes.log")" -eq 4 ] || fail "$(cat "${HUB}/writes.log")"
}

@test "a merge call that fails, but has merged, is a success and keeps the approval" {
    merge_project
    task_pr
    on merge-done 'echo "timeout" >&2; exit 1'
    merge_exits 0
    [ "${output}" = "PR #5 (task/t-1-do-it) is merged at ${SHA}." ] || fail "${output}"
    assert_writes "review
merge -R acme/widgets --merge --match-head-commit ${SHA}"
}

@test "a merge that arrives only after the approval is withdrawn is reported as merged" {
    merge_project
    task_pr
    on merge 'echo "timeout" >&2; exit 1'
    on dismiss-done 'change pr.json ".state = \"MERGED\""'
    merge_exits 0
    says "after"
    [ "${output}" = "PR #5 (task/t-1-do-it) is merged at ${SHA}." ] || fail "${output}"
}

@test "a state that stays unknown is said clearly, and the approval is withdrawn all the same" {
    merge_project
    task_pr
    on merge 'echo "timeout" >&2; exit 1'
    on state 'echo "no answer" >&2; exit 1'
    merge_exits 1
    says "unknown whether PR #5 was merged"
    says "https://github.com/acme/widgets/pull/5"
    says "timeout"
    says_not "was not merged"
    assert_no_approval
    # GitHub is asked before anything is dismissed.
    first="$(grep -nE -- '--json state,headRefOid ' "${CALLS}" | head -n 1 | cut -d: -f1)"
    [ "${first}" -lt "$(grep -n '^api --method PUT' "${CALLS}" | head -n 1 | cut -d: -f1)" ]
}

@test "a PR that somebody else merged at another commit, or closed, is not a success" {
    merge_project
    task_pr
    on merge "${PUSH}" 'change pr.json ".state = \"MERGED\""'
    merge_exits 1
    says "merged at another commit"
    assert_no_approval

    pr_is ".state = \"OPEN\" | .headRefOid = \"${SHA}\""
    on merge 'change pr.json ".state = \"CLOSED\""' 'echo "Pull request is closed" >&2; exit 1'
    merge_exits 2
    says "was not merged"
    assert_no_approval
}

@test "gh reports success, but the PR stays open: not a success" {
    merge_project
    task_pr
    on merge 'exit 0'
    merge_exits 1
    says "still open"
    assert_no_approval
    # An answer that is only late is waited for.
    : > "${HUB}/writes.log"
    echo '[]' > "${HUB}/reviews.json"
    on merge 'change pr.json ".state = \"MERGED\" | .late = 1"' 'exit 0'
    on state 'if [ "$("${REAL_JQ}" .late "${HUB}/pr.json")" = 1 ]; then
        "${REAL_JQ}" ".late = 0" "${HUB}/pr.json" > "${HUB}/p" && mv "${HUB}/p" "${HUB}/pr.json"; echo "OPEN $("${REAL_JQ}" -r .headRefOid "${HUB}/pr.json")"; exit 0; fi'
    merge_exits 0
    assert_merged
    assert_writes "review
merge -R acme/widgets --merge --match-head-commit ${SHA}"
}

@test "a review that GitHub refuses, or answers oddly, leads to no merge and leaves no approval" {
    merge_project
    task_pr
    on review 'echo "gh: Validation Failed (HTTP 422)" >&2; exit 1'
    merge_exits 1
    says "Validation Failed"
    assert_writes review
    # It arrived, but the answer got lost.
    rm "${HUB}/on-review"
    for answer in 'echo "timeout" >&2; exit 1' 'echo "nonsense"; exit 0' "echo \"700 APPROVED $(printf '%040d' 7)\"; exit 0"; do
        : > "${HUB}/writes.log"
        echo '[]' > "${HUB}/reviews.json"
        on review-done "${answer}"
        merge_exits 1
        assert_no_approval
        assert_not_merged
        assert_writes "review
dismiss 700"
    done
    # It arrives only after GitHub was asked for it the first time.
    : > "${HUB}/writes.log"
    echo '[]' > "${HUB}/reviews.json"
    on review-done 'mv "${HUB}/reviews.json" "${HUB}/late"; echo "[]" > "${HUB}/reviews.json"; echo "timeout" >&2; exit 1'
    on reviews 'if [ -e "${HUB}/asked" ] && [ -e "${HUB}/late" ]; then mv "${HUB}/late" "${HUB}/reviews.json"; fi; touch "${HUB}/asked"'
    merge_exits 1
    assert_no_approval
    assert_writes "review
dismiss 700"
}

@test "an interruption at any moment leaves no valid approval behind" {
    merge_project
    task_pr
    # Ctrl-C reaches gh as well. The others may only reach the script, or gh could finish first.
    for signal in INT:130 HUP:129 TERM:143; do
        for moment in review review-done merge; do
            for dies in 'echo "gh: canceled" >&2; exit 1' ":"; do
                fresh_pr
                on "${moment}" "kill -${signal%:*} \"\$(cat \"\${HUB}/pid\")\"" "rm \"\${HUB}/on-${moment}\"" "${dies}"
                if [ "${moment}${dies}" = "merge:" ]; then
                    merge_exits "${signal#*:}" # gh merged before the script could react
                    assert_merged
                    says "is merged at"
                else
                    merge_exits "${signal#*:}"
                    assert_not_merged
                    assert_no_approval
                    says "interrupted"
                fi
                [ "$(grep -c '^merge' "${HUB}/writes.log")" -le 1 ]
                [ "$(grep -c '^review' "${HUB}/writes.log")" -eq 1 ]
            done
        done
    done
}

@test "an interrupted merge of an own PR reports what became of it" {
    merge_project
    own_pr
    on merge 'kill -INT "$(cat "${HUB}/pid")"; echo "gh: canceled" >&2; exit 1'
    merge_exits 130 --reviewer agy
    says "PR #5 was not merged: captain.sh was interrupted."
    says_not "withdrawn"
    assert_not_merged
}

@test "a second interruption, and a terminal that is gone, don't stop the withdrawal" {
    merge_project
    task_pr
    on merge 'kill -HUP "$(cat "${HUB}/pid")"; echo "gh: canceled" >&2; exit 1'
    on dismiss 'kill -INT "$(cat "${HUB}/pid")"; kill -HUP "$(cat "${HUB}/pid")"'
    merge_exits 129
    assert_no_approval

    echo '[]' > "${HUB}/reviews.json"
    rm "${HUB}/on-dismiss"
    # Nobody reads the output any more: each write to it fails.
    # shellcheck disable=SC2016 # for the inner bash
    run bash -c '{ echo $BASHPID > "${HUB}/pid"; exec bash "$@"; } 2>&1 | true' _ "${CLONE}/scripts/captain.sh" \
        merge 5 "${SHA}" --key "${KEY}" --review x
    for _ in $(seq 100); do
        ! kill -0 "$(cat "${HUB}/pid")" 2>/dev/null || { "${BATS_SLEEP:-/bin/sleep}" 0.1; continue; }
        break
    done
    assert_no_approval
    assert_not_merged
}

@test "if the approval can't be dismissed either, it says so and how the human removes it" {
    merge_project
    task_pr
    on merge 'echo "timeout" >&2; exit 1'
    on dismiss 'echo "gh: Server Error (HTTP 502)" >&2; exit 1'
    merge_exits 1
    says "PR #5 was not merged"
    says "approval may still be valid"
    says "HTTP 502"
    says "https://github.com/acme/widgets/pull/5"
    says "Dismiss review"
    says "reviews/700/dismissals"
    # A dismissal that works at a later try is enough.
    echo '[]' > "${HUB}/reviews.json"
    on dismiss 'if [ ! -e "${HUB}/again" ]; then touch "${HUB}/again"; echo "gh: Server Error (HTTP 502)" >&2; exit 1; fi'
    merge_exits 2
    assert_no_approval
    says_not "may still be valid"
    # The list can't be read, but the dismissal itself was confirmed.
    echo '[]' > "${HUB}/reviews.json"
    rm "${HUB}/on-dismiss"
    on reviews 'echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1'
    merge_exits 2
    assert_no_approval
    # Already void, and the list can't be read to prove it.
    echo '[]' > "${HUB}/reviews.json"
    on merge "${VOID}" 'echo "timeout" >&2; exit 1'
    merge_exits 1
    says "approval may still be valid"
}

@test "every approval by a Captain is withdrawn, also an older one, but not the human's own and not those of others" {
    merge_project
    task_pr
    on review-done 'change reviews.json ". + [
        {id: 801, user: {login: \"human\"}, state: \"APPROVED\", commit_id: \"x\", body: \"\"},
        {id: 802, user: {login: \"other\"}, state: \"APPROVED\", commit_id: \"x\", body: .[0].body},
        {id: 803, user: null, state: \"APPROVED\", commit_id: \"x\", body: null},
        (.[0] | .id = 699)]"' 'echo "timeout" >&2; exit 1'
    merge_exits 1
    left="$("${REAL_JQ}" -c '[.[] | select(.state == "APPROVED") | .id]' "${HUB}/reviews.json")"
    [ "${left}" = "[801,802,803]" ] || fail "${left}" "${stderr}"
}

@test "nothing in merge can turn on auto-merge, delete a branch or ask a question" {
    merge_project
    task_pr
    merge_exits 0
    run cat "${CALLS}"
    assert_output_lacks "--auto"
    assert_output_lacks "delete"
    [ -n "$(in_seed ls-remote "${HUB}/widgets.git" refs/pull/5/head)" ]
}
