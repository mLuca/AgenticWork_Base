#!/usr/bin/env bats
# scripts/agent-pr.sh: `just publish` and `just close-superseded` (spec 0001 §4.2, §4.3, §4.7, §5, §8).
# Pushes land in a local bare origin; `gh` is the stub from stub-gh.bash and the gate (`just`) is
# stubbed as well.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    command -v taskmd >/dev/null || skip "taskmd not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GIT_ASKPASS SSH_ASKPASS

    # Gate stub: records its arguments and what was already pushed, exits with $STUB_GATE_RC.
    GATE_LOG="${BATS_TEST_TMPDIR}/gate.log"
    export GATE_LOG
    cat > "${STUB_GH_DIR}/bin/just" <<'STUB'
#!/usr/bin/env bash
printf '%s pushes=%s\n' "$*" "$(wc -l < "${STUB_GIT_LOG}")" >> "${GATE_LOG}"
echo "gate output"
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

# GitHub accepts everything: token, protected main, no open PR, and creating one.
github_ready() {
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond 'api *repos/acme/widgets/rules/branches/main*' "${RULES}"
    stub_gh_respond 'pr list *' "${1:-[]}"
    stub_gh_respond 'pr create *' "${URL}"
    stub_gh_respond 'pr edit *' "${URL}"
    stub_gh_respond 'pr close *'
}

open_pr() { printf '[{"url":"%s","isCrossRepository":false}]' "${1:-${URL}}"; }

# The arguments of the logged `gh pr <create|edit>` call, with real newlines again.
gh_call() { grep "pr $1 " "${STUB_GH_LOG}" | sed 's/\\n/\n/g'; }

pushed() { git -C "${BARE}" rev-parse --verify --quiet "refs/heads/$1"; }

assert_nothing_published() {
    [ ! -s "${STUB_GIT_LOG}" ] || fail "pushed:" "$(cat "${STUB_GIT_LOG}")"
    run grep -E 'pr (create|edit|close)' "${STUB_GH_LOG}"
    [ "${status}" -ne 0 ] || fail "called gh: ${output}"
}

# --- publish: the normal path ----------------------------------------------------

@test "publish: runs the gate, pushes, opens a draft PR and prints only the envelope" {
    completed_task
    github_ready
    head="$(git rev-parse HEAD)"
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "[PR:OPENED] task=t-1 branch=${BRANCH} pr=${URL}" ] || fail "${output}"
    [ "$(cat "${GATE_LOG}")" = "check pushes=0" ]
    [ "$(pushed "${BRANCH}")" = "${head}" ]
    [ "$(git rev-parse --abbrev-ref '@{upstream}')" = "origin/${BRANCH}" ]
    [ "$(wc -l < "${STUB_GIT_LOG}")" -eq 1 ]
    run cat "${STUB_GIT_LOG}"
    assert_output_lacks force
    output="$(gh_call create)"
    assert_output_contains "-R acme/widgets"
    assert_output_contains "--draft"
    assert_output_contains "--base main --head ${BRANCH}"
    assert_output_contains "--title Add the \"first\" widget, it's new"
    # No task state is written or committed.
    [ "$(git rev-parse HEAD)" = "${head}" ]
    [ -z "$(git status --porcelain)" ]
}

@test "publish: works from a subdirectory, and gates on check-template in the template" {
    git switch -q -c x
    : > .agentic-template
    commit_all "template"
    git update-ref refs/remotes/origin/main HEAD
    completed_task
    github_ready
    cd src
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(cat "${GATE_LOG}")" = "check-template pushes=0" ]
}

@test "publish: the body links task and spec at the pushed commit and sums up the reviews" {
    completed_task
    github_ready
    pr publish t-1
    blob="https://github.com/acme/widgets/blob/$(git rev-parse HEAD)"
    output="$(gh_call create)"
    assert_output_contains "[t-1](${blob}/tasks/grp/t-1-one.md)"
    assert_output_contains "(${blob}/docs/specs/0007-widgets.md)"
    assert_output_lacks "0000-template"
    assert_output_contains "- Round 1/3: CHANGES_REQUESTED — 1) fix the ümlaut"
    assert_output_contains "- Round 2/3: APPROVED — all good"
    assert_output_lacks "Handed off"
}

@test "publish: a long review summary is shortened without breaking characters" {
    completed_task
    printf '\nReviewer (Round 3/3): APPROVED — %s\n' "$(printf 'ü%.0s' {1..900})" >> tasks/grp/.worklogs/t-1.md
    commit_all "long"
    github_ready
    pr publish t-1
    output="$(gh_call create | grep 'Round 3/3')"
    [[ "${output}" == *"üü…" ]] || fail "${output}"
    [ "${#output}" -lt 600 ]
}

@test "publish: a task without spec or worklog still gets a body" {
    git switch -q -c "${BRANCH}"
    task_md completed approved | sed 's#docs/specs#docs/other#g' > tasks/grp/t-1-one.md
    commit_all "complete"
    github_ready
    pr publish t-1
    output="$(gh_call create)"
    assert_output_contains "Spec: none"
    assert_output_contains "No review rounds recorded"
}

# --- publish: Gate changes -------------------------------------------------------

@test "publish: Gate changes lists exactly the changed gate files" {
    printf 'gone\n' > justfile
    commit_all "base"
    git update-ref refs/remotes/origin/main HEAD
    git switch -q -c "${BRANCH}"
    gate=(justfile template.just scripts/a.sh tests/a.bats .github/workflows/ci.yml .githooks/pre-push .agents/skills/x/SKILL.md .claude/settings.json)
    others=(.claude/other.json docs/scripts/a.md scripts-old/b.sh src/justfile README.md)
    git rm -q justfile
    for f in "${gate[@]:1}" "${others[@]}"; do
        mkdir -p "$(dirname "${f}")"
        printf '%s\n' "${f}" > "${f}"
    done
    task_md completed approved > tasks/grp/t-1-one.md
    commit_all "all"
    # Changes that only main has are not part of this PR.
    git switch -q main
    mkdir -p scripts
    printf 'x\n' > scripts/main-only.sh
    commit_all "main moves on"
    git update-ref refs/remotes/origin/main HEAD
    git switch -q "${BRANCH}"
    github_ready
    pr publish t-1
    output="$(gh_call create | sed -n '/^## Gate changes/,/^## /p' | grep '^- ' | sort)"
    want="$(printf -- '- `%s`\n' "${gate[@]}" | sort)"
    [ "${output}" = "${want}" ] || fail "${output}"
}

@test "publish: a gate file that was moved away is listed, and no gate change is 'none'" {
    mkdir -p scripts
    printf 'some\nlong\nscript\n' > scripts/guard.sh
    printf 'another\nlong\ntest\n' > scripts/inner.sh
    commit_all "guard"
    git update-ref refs/remotes/origin/main HEAD
    completed_task
    github_ready
    pr publish t-1
    output="$(gh_call create | sed -n '/^## Gate changes/,$p')"
    assert_output_contains "none"
    git mv scripts/guard.sh src/guard.sh
    mkdir -p tests
    git mv scripts/inner.sh tests/inner.sh
    commit_all "move"
    pr publish t-1
    output="$(gh_call create | tail -n 5)"
    assert_output_contains '- `scripts/guard.sh`'
    assert_output_contains '- `scripts/inner.sh`'
    assert_output_contains '- `tests/inner.sh`'
}

# --- publish: reuse --------------------------------------------------------------

@test "publish: an open PR is reused and gets the body of the pushed head" {
    completed_task
    github_ready "$(open_pr)"
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "[PR:OPENED] task=t-1 branch=${BRANCH} pr=${URL}" ] || fail "${output}"
    [ "$(pushed "${BRANCH}")" = "$(git rev-parse HEAD)" ]
    output="$(gh_call edit)"
    assert_output_contains "pr edit ${URL}"
    assert_output_contains "blob/$(git rev-parse HEAD)/"
    assert_output_contains "## Gate changes"
    [ -z "$(gh_call create)" ]
}

@test "publish: only open PRs of this repository are considered for reuse" {
    completed_task
    github_ready '[{"url":"https://github.com/acme/widgets/pull/99","isCrossRepository":true}]'
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [[ "${output}" == *"pr=${URL}" ]] || fail "${output}"
    [ -z "$(gh_call edit)" ]
    grep -q -- "pr list .*--head ${BRANCH} .*--state open" "${STUB_GH_LOG}"
}

# --- publish: plan/* and fix/* ---------------------------------------------------

@test "publish: plan and fix branches need no id and use their first commit's subject" {
    github_ready
    for b in plan/p fix/f; do
        git switch -q -c "${b}" main
        printf '%s\n' "${b}" > src/b.txt
        commit_all "docs: first of ${b}"
        printf 'more\n' >> src/b.txt
        commit_all "docs: second"
        run --separate-stderr pr publish
        [ "${status}" -eq 0 ] || fail "${stderr}"
        [ "${output}" = "[PR:OPENED] task=- branch=${b} pr=${URL}" ] || fail "${output}"
        output="$(gh_call create | sed -n "/--head ${b//\//\\/} /,\$p")"
        assert_output_contains "--title docs: first of ${b} "
        assert_output_contains "- docs: second"
        assert_output_contains "## Gate changes"
    done
}

@test "publish: a fix branch with a task id is titled from the task" {
    git switch -q -c fix/f
    printf 'v2\n' > src/a.txt
    commit_all "fix: it"
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    output="$(gh_call create)"
    assert_output_contains '--title Add the "first" widget'
}

# --- publish: refusals -----------------------------------------------------------

@test "publish: refuses main, master, other branches and a detached HEAD" {
    github_ready
    for b in main master feature/x; do
        git switch -q -C "${b}"
        run pr publish
        [ "${status}" -eq 1 ] || fail "${b}: exit ${status}"
        assert_output_contains "task/*, plan/* or fix/*"
    done
    git switch -q --detach
    run pr publish
    [ "${status}" -eq 1 ]
    assert_nothing_published
}

@test "publish: refuses a task branch without its own id" {
    completed_task
    github_ready
    for args in "" "t-2" "t"; do
        # shellcheck disable=SC2086 # no argument on purpose
        run pr publish ${args}
        [ "${status}" -eq 1 ] || fail "'${args}': exit ${status}"
    done
    # t-1 is a task, but this branch belongs to another one, also when that id starts with t-1.
    task_md completed approved | sed 's/^id: .*/id: "t-1-b"/' > tasks/grp/t-1-b.md
    commit_all "t-1-b"
    for b in task/t-3-x task/t-1-b-x; do
        git switch -q -c "${b}"
        run pr publish t-1
        [ "${status}" -eq 1 ] || fail "${b}: exit ${status}"
        assert_output_contains "not a branch of task t-1"
    done
    assert_nothing_published
}

@test "publish: refuses a task that is not completed and approved" {
    git switch -q -c "${BRANCH}"
    github_ready
    for state in "in-review approved" "completed" "completed unapproved" "blocked approved"; do
        # shellcheck disable=SC2086 # status and tag
        task_md ${state} > tasks/grp/t-1-one.md
        commit_all "${state}"
        run pr publish t-1
        [ "${status}" -eq 1 ] || fail "${state}: exit ${status}"
        assert_output_contains "just record-verdict t-1 complete"
    done
    assert_nothing_published
}

@test "publish: refuses modified, staged and untracked files" {
    completed_task
    github_ready
    printf 'x\n' > "src/new.txt"
    run pr publish t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "src/new.txt"
    git add src/new.txt
    run pr publish t-1
    [ "${status}" -eq 1 ]
    git rm -q -f src/new.txt
    printf 'x\n' > src/a.txt
    run pr publish t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "src/a.txt"
    assert_nothing_published
}

@test "publish: refuses a branch without commits of its own" {
    git switch -q -c plan/empty
    github_ready
    run pr publish
    [ "${status}" -eq 1 ]
    assert_output_contains "no commits"
    assert_nothing_published
}

@test "publish: without a token it prints runnable host commands and exits 3" {
    completed_task
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
    [ ! -s "${STUB_GH_LOG}" ]
    [ ! -s "${GATE_LOG}" ]
    [[ "${stderr}" == *"no GH_TOKEN"* ]] || fail "${stderr}"
    sed -n '/^    git push/,$p' <<<"${stderr}" > "${BATS_TEST_TMPDIR}/host.sh"
    assert_nothing_published
    # Run the printed commands as the human would, with their own login.
    stub_gh_respond 'pr create *' "${URL}"
    run bash -e "${BATS_TEST_TMPDIR}/host.sh"
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(pushed "${BRANCH}")" = "$(git rev-parse HEAD)" ]
    output="$(gh_call create)"
    assert_output_contains "--title Add the \"first\" widget, it's new"
    assert_output_contains "- Round 2/3: APPROVED — all good"
    assert_output_contains "## Gate changes"
}

@test "publish: an unverified main or an unreachable API exits 3 with the host commands" {
    completed_task
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond --once 'api *' '[{"type":"pull_request"}]'
    stub_gh_respond --rc 1 --stderr "gh: Server Error (HTTP 502)" 'api *'
    for _ in 1 2; do
        run --separate-stderr pr publish t-1
        [ "${status}" -eq 3 ] || fail "exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [[ "${stderr}" == *"not verified"*"    git push -u origin ${BRANCH}"* ]] || fail "${stderr}"
    done
    [ ! -s "${GATE_LOG}" ]
    assert_nothing_published
}

@test "publish: refuses an SSH origin with the switch command" {
    completed_task
    github_ready
    git remote set-url origin git@github.com:acme/widgets.git
    run pr publish t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "git remote set-url origin https://github.com/acme/widgets.git"
    assert_nothing_published
}

@test "publish: a failing gate stops it before the push" {
    completed_task
    github_ready
    STUB_GATE_RC=1 run --separate-stderr pr publish t-1
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"gate output"*"just check failed"* ]] || fail "${stderr}"
    assert_nothing_published
}

@test "publish: GitHub's workflow-file rejection exits 3 and opens no PR" {
    completed_task
    github_ready
    stub_git_push_reject ' ! [remote rejected] x -> x (refusing to allow a Personal Access Token to create or update workflow `.github/workflows/ci.yml` without `workflow` scope)'
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"needs host push (workflow files changed)"*"    git push -u origin ${BRANCH}"* ]] || fail "${stderr}"
    [ -z "$(gh_call create)" ]
}

@test "publish: a failure after the push says that the branch is already pushed" {
    completed_task
    printf 'GH_TOKEN=tok-pr\n' > .env
    stub_gh_respond 'api *' "${RULES}"
    stub_gh_respond --once 'pr list *' '[]'
    stub_gh_respond --once --rc 1 --stderr "gh: Server Error (HTTP 502)" 'pr create *'
    stub_gh_respond 'pr list *' '{"message":"odd"}'
    for _ in 1 2; do
        run --separate-stderr pr publish t-1
        [ "${status}" -eq 1 ] || fail "exit ${status}"
        [ -z "${output}" ] || fail "${output}"
        [[ "${stderr}" == *"already pushed"* ]] || fail "${stderr}"
    done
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

# --- recipes and usage -----------------------------------------------------------

@test "just recipes: pass arguments, stdout and exit codes through" {
    rm "${STUB_GH_DIR}/bin/just"
    hash -r
    command -v just >/dev/null || skip "just not installed"
    mkdir -p scripts
    # The real gate cannot run in this fixture.
    { grep -v '^check:' "${REPO_ROOT}/justfile"; printf '\ncheck:\n    @echo gate ran\n'; } \
        | sed '/^# Fails loudly until/,/All verification checks passed/d' > justfile
    cp "${REPO_ROOT}"/scripts/agent-*.sh scripts/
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
    rm .env
    run just close-superseded t-1 12
    [ "${status}" -eq 3 ] || fail "${output}"
    git switch -q main
    run just publish
    [ "${status}" -eq 1 ]
}

@test "usage: unknown commands and wrong argument counts fail" {
    for args in "" "nope" "publish a b" "close-superseded" "close-superseded t-1" "close-superseded t-1 12 x"; do
        # shellcheck disable=SC2086 # split on purpose
        run pr ${args}
        [ "${status}" -eq 1 ] || fail "'${args}': ${output}"
        assert_output_contains "usage"
    done
}
