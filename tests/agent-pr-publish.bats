#!/usr/bin/env bats
# scripts/agent-pr.sh: `just publish` (spec 0001 §4.2, §4.10, §5, §8; the merge gate: spec 0002 §4.4).

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load agent-pr-helper
    agent_pr_setup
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
    gate=(justfile template.just scripts/a.sh tests/a.bats .github/workflows/ci.yml .githooks/pre-push .agents/skills/x/SKILL.md .claude/settings.json .agenticwork.json)
    gate+=(.claude/other.json Scripts/b.sh .devcontainer/x .devcontainer.json base-image/guards/x sub/.agents/skills/x/SKILL.md)
    others=(docs/.agenticwork.json docs/scripts/a.md scripts-old/b.sh src/justfile README.md base-image/x sub/.devcontainer/x
        docs/CLAUDE.md.txt src/claude/x)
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
    assert_gates "${gate[@]}"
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

@test "publish: Gate changes also lists files at or below main's pr.gate_paths" {
    main_config '{"pr": {"gate_paths": ["package.json", "conf/lint/"]}}'
    completed_task
    change package.json conf/lint/a.toml conf/lint/deep/b.toml conf/other.toml conf/lint-old/c.toml src/package.json scripts/x.sh
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    assert_gates package.json conf/lint/a.toml conf/lint/deep/b.toml scripts/x.sh
}

@test "publish: pr.gate_paths are plain paths, so pathspec magic and globs hide and widen nothing" {
    main_config '{"pr": {"gate_paths": [":(exclude)scripts", ":!tests", ":^.github", "*", "src/*.txt", "[a-z]x"]}}'
    completed_task # changes src/a.txt
    change scripts/x.sh tests/x.bats .github/x.yml other.txt ax '[a-z]x/y'
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    assert_gates scripts/x.sh tests/x.bats .github/x.yml '[a-z]x/y'
}

@test "publish: every file that captain.sh protects is a gate change" {
    completed_task
    # The files come from the lists of captain.sh itself, so a new entry is covered at once.
    # shellcheck source=/dev/null
    . <(sed -n '/^\(PROTECTED_PATHS\|AGENT_FILES\)="/,/"$/p' "${REPO_ROOT}/scripts/captain.sh")
    mapfile -t files < <(
        while IFS= read -r entry; do printf '%s\n' "${entry}/x" "${entry^^}"; done <<<"${PROTECTED_PATHS}"
        while IFS= read -r entry; do printf '%s\n' "${entry}/x" "sub/${entry}" "sub/dir/${entry^^}/y"; done <<<"${AGENT_FILES}"
    )
    [ "${#files[@]}" -gt 50 ] || fail "only ${#files[@]} files"
    change "${files[@]}"
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    assert_gates "${files[@]}"
}

@test "publish: an entry of pr.gate_paths matches only from the root and in its own case" {
    main_config '{"pr": {"gate_paths": ["conf/lint", "Makefile"]}}'
    completed_task
    change Makefile makefile sub/Makefile conf/lint/a conf/Lint/a sub/conf/lint/a
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    assert_gates Makefile conf/lint/a
}

@test "publish: odd file names neither hide a gate change nor make one" {
    main_config '{"pr": {"gate_paths": ["own dir", "a?b"]}}'
    completed_task
    gate=(./-x/AGENTS.md 'scripts/a "b"' 'scripts/c\d' 'scripts/[x]*' $'\xc3\xbc x/CLAUDE.md' '"q"/.mcp.json' 'a\b/GEMINI.md' $'own dir/\xc3\xb6 "\\')
    change "${gate[@]}" $'scripts/e\nf' $'a\nb/CLAUDE.md' $'own dir/\t' \
        $'x\nAGENTS.md' $'AGENTS.md\nx' $'x\nscripts/y' $'a\nb/x' '"CLAUDE.md"' 'CLAUDE.md\x' ' AGENTS.md' $'\xc3\xbcCLAUDE.md'
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    # A control character is shown as a question mark, so that every file stays on one line.
    assert_gates "${gate[@]#./}" 'scripts/e?f' 'a?b/CLAUDE.md' 'own dir/?'
}

@test "publish: a file name with backticks is one code span in the Gate changes" {
    completed_task
    change 'scripts/a`@someone`b' 'scripts/a``b`c' 'scripts/end`' '`start/AGENTS.md' '```/CLAUDE.md' scripts/plain.sh 'scripts/space '
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    # The fence is longer than any row of backticks in the name. Markdown removes one space on each side again.
    cat > "${BATS_TEST_TMPDIR}/want" <<'LIST'
- ```` ```/CLAUDE.md ````
- `` `start/AGENTS.md ``
- `` scripts/a`@someone`b ``
- ``` scripts/a``b`c ```
- `` scripts/end` ``
- `scripts/plain.sh`
- `scripts/space `
LIST
    gh_call create | sed -n '/^## Gate changes/,$p' | grep '^- ' > "${BATS_TEST_TMPDIR}/got"
    diff <(LC_ALL=C sort "${BATS_TEST_TMPDIR}/want") <(LC_ALL=C sort "${BATS_TEST_TMPDIR}/got") || fail "the list differs"
}

@test "publish: without a repository name, the task's path is one code span as well" {
    completed_task
    git remote set-url origin git@github.com:acme/widgets.git
    # Without a token, the body is in the commands for the host.
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 3 ] || fail "${stderr}"
    output="${stderr}"
    assert_output_contains '- Task: t-1 (`tasks/grp/t-1-one.md`)'
    assert_output_contains '- Spec: 0007-widgets (`docs/specs/0007-widgets.md`)'
    git mv tasks/grp/t-1-one.md 'tasks/grp/t-1-a`@someone`b.md'
    commit_all "rename"
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 3 ] || fail "${stderr}"
    output="${stderr}"
    assert_output_contains '- Task: t-1 (`` tasks/grp/t-1-a`@someone`b.md ``)'
}

@test "publish: as_code is the same as in captain.sh" {
    for script in captain agent-pr; do
        sed -n '/^as_code() {$/,/^}$/p' "${REPO_ROOT}/scripts/${script}.sh" > "${BATS_TEST_TMPDIR}/${script}"
        [ -s "${BATS_TEST_TMPDIR}/${script}" ] || fail "${script}.sh has no as_code"
    done
    diff "${BATS_TEST_TMPDIR}/captain" "${BATS_TEST_TMPDIR}/agent-pr" || fail "captain.sh and agent-pr.sh differ"
}

@test "publish: a deleted file, a link and an ignored submodule in the place of a folder are gate changes" {
    change sub/CLAUDE.md
    git update-ref refs/remotes/origin/main HEAD
    completed_task
    git rm -q sub/CLAUDE.md
    ln -s src .codex
    printf '[submodule "x"]\n\tpath = .gemini\n\turl = ./x\n\tignore = all\n' > .gitmodules
    git add .gitmodules .codex
    git update-index --add --cacheinfo "160000,$(git rev-parse HEAD),.gemini"
    git commit -qm "links"
    mkdir .gemini
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    assert_gates sub/CLAUDE.md .codex .gemini
}

@test "publish: if the changed files can't be listed or searched, it stops before the push" {
    main_config '{"pr": {"gate_paths": ["conf"]}}'
    completed_task
    github_ready
    # The comparison fails: first in awk, then in each call of git diff.
    printf '#!/bin/sh\nexit 2\n' > "${STUB_GH_DIR}/bin/awk"
    chmod +x "${STUB_GH_DIR}/bin/awk"
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [[ "${stderr}" == *"could not compare ${BRANCH} with origin/main"* ]] || fail "${stderr}"
    assert_nothing_published
    rm "${STUB_GH_DIR}/bin/awk"
    cp "${STUB_GH_DIR}/bin/git" "${BATS_TEST_TMPDIR}/git-works"
    for n in 1 2; do
        echo 0 > "${BATS_TEST_TMPDIR}/count"
        cat > "${STUB_GH_DIR}/bin/git" <<STUB
#!/usr/bin/env bash
case " \$* " in
    *" --name-only "*origin/main...HEAD*)
        n="\$((\$(cat "${BATS_TEST_TMPDIR}/count") + 1))"
        echo "\${n}" > "${BATS_TEST_TMPDIR}/count"
        [ "\${n}" -ne ${n} ] || exit 128 ;;
esac
exec "${BATS_TEST_TMPDIR}/git-works" "\$@"
STUB
        run --separate-stderr pr publish t-1
        [ "${status}" -eq 1 ] || fail "exit ${status} for call ${n}" "${stderr}"
        [[ "${stderr}" == *"could not compare ${BRANCH} with origin/main"* ]] || fail "${stderr}"
        assert_nothing_published
    done
}

@test "publish: a branch cannot change its own gate paths" {
    main_config '{"pr": {"gate_paths": ["conf"]}}'
    completed_task
    printf '{"pr": {"gate_paths": ["src"]}}\n' > .agenticwork.json
    change conf/x.toml
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    assert_gates .agenticwork.json conf/x.toml
}

@test "publish: an invalid config on main stops it before the gate and the push" {
    main_config '{"pr": {"gate_paths": ["../x"]}}'
    completed_task
    printf '{}\n' > .agenticwork.json # the branch's own copy doesn't help
    commit_all "fix the config"
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [ -z "${output}" ]
    [[ "${stderr}" == *"pr.gate_paths"*"../x"* ]] || fail "${stderr}"
    [ ! -s "${GATE_LOG}" ]
    assert_nothing_published
}

# --- publish: reuse --------------------------------------------------------------

@test "publish: an open PR is reused and gets the body of the pushed head" {
    completed_task
    github_ready "$(open_pr)"
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "[PR:OPENED] task=t-1 branch=${BRANCH} pr=${URL}" ] || fail "${output}"
    [ "$(pushed "${BRANCH}")" = "$(git rev-parse HEAD)" ]
    output="$(gh_call refresh)"
    assert_output_contains "repos/acme/widgets/pulls/7 "
    assert_output_contains "blob/$(git rev-parse HEAD)/"
    assert_output_contains "## Gate changes"
    [ -z "$(gh_call create)" ]
}

@test "publish: the refreshed body arrives unchanged, whatever characters it has" {
    local subject='@me "double" '"'single'"' $HOME $(id) `id` \n 100% [a]=b & <c>' created args
    git switch -q -c fix/odd-text
    printf 'v2\n' > src/a.txt
    commit_all "${subject}"
    # Keep the last call's exact arguments per kind: the log of the stub flattens them.
    mv "${STUB_GH_DIR}/bin/gh" "${STUB_GH_DIR}/bin/gh-stub"
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\0' "$@" > "${STUB_GH_DIR}/args-$1-$2"
exec "${STUB_GH_DIR}/bin/gh-stub" "$@"
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"

    github_ready
    run --separate-stderr pr publish
    [ "${status}" -eq 0 ] || fail "${stderr}"
    mapfile -d '' -t args < "${STUB_GH_DIR}/args-pr-create"
    created="${args[-1]}"
    [[ "${created}" == *$'\n'"- ${subject}"$'\n'* ]] || fail "${created}"

    stub_gh_reset
    github_ready "$(open_pr)"
    run --separate-stderr pr publish
    [ "${status}" -eq 0 ] || fail "${stderr}"
    mapfile -d '' -t args < "${STUB_GH_DIR}/args-api--X"
    [ "${args[-1]}" = "body=${created}" ] || fail "${args[@]}"
    # Only the raw flag takes a value literally: -F would read a file for a leading @.
    [ "${args[-2]}" = -f ] || fail "${args[@]}"
}

@test "publish: only open PRs of this repository are considered for reuse" {
    completed_task
    github_ready '[{"url":"https://github.com/acme/widgets/pull/99","isCrossRepository":true}]'
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [[ "${output}" == *"pr=${URL}" ]] || fail "${output}"
    [ -z "$(gh_call refresh)" ]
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

# --- declared merge gate (spec 0002 §4.4) -------------------------------------------

# with_pr_rules <rule parameters>...: $RULES with one pull_request rule per argument instead of its own.
with_pr_rules() {
    printf '%s\n' "$@" | jq -cs --argjson rules "${RULES}" \
        'map({type: "pull_request", parameters: .}) + ($rules | map(select(.type != "pull_request")))'
}
NO_APPROVAL='{"required_approving_review_count":0,"dismiss_stale_reviews_on_push":false,"require_last_push_approval":false}'
APPROVAL='{"required_approving_review_count":1,"dismiss_stale_reviews_on_push":true,"require_last_push_approval":true}'

@test "merge gate approval: publish pushes when main also requires the human's approval" {
    main_config '{"github": {"merge_gate": "approval"}}'
    completed_task
    RULES="$(with_pr_rules "${NO_APPROVAL}" "${APPROVAL}")"
    github_ready
    run --separate-stderr pr publish t-1
    [ "${status}" -eq 0 ] || fail "exit ${status}" "${stderr}"
    [ "${output}" = "[PR:OPENED] task=t-1 branch=${BRANCH} pr=${URL}" ] || fail "${output}"
    [ "$(pushed "${BRANCH}")" = "$(git rev-parse HEAD)" ]
}

@test "merge gate approval: publish exits 3 without a qualifying rule, whatever the branch declares" {
    main_config '{"github": {"merge_gate": "approval"}}'
    completed_task
    printf '{"github": {"merge_gate": "human"}}\n' > .agenticwork.json
    commit_all "lower the gate"
    local all="${RULES}" case
    local -A cases=(
        [missing]="$(with_pr_rules "${NO_APPROVAL}")"
        [no approvals]="$(with_pr_rules "${APPROVAL/:1/:0}")"
        [stale approvals stay]="$(with_pr_rules "${APPROVAL/push\":true/push\":false}")"
        [last push not approved]="$(with_pr_rules "${APPROVAL/approval\":true/approval\":false}")"
        [spread]="$(with_pr_rules "${APPROVAL/push\":true/push\":false}" "${APPROVAL/approval\":true/approval\":false}")"
    )
    for case in "${!cases[@]}"; do
        RULES="${cases[${case}]}"
        [ "${RULES}" != "${all}" ] || fail "${case}: the rules are unchanged"
        stub_gh_reset
        github_ready
        run --separate-stderr pr publish t-1
        [ "${status}" -eq 3 ] || fail "${case}: exit ${status}" "${stderr}"
        [ -z "${output}" ] || fail "${output}"
        [[ "${stderr}" == *"just setup-github"*"    git push -u origin ${BRANCH}"* ]] || fail "${case}: ${stderr}"
    done
    [ ! -s "${GATE_LOG}" ]
    assert_nothing_published
}

@test "merge gate human: publish works as before, also when the approval ruleset exists" {
    main_config '{"github": {"merge_gate": "human"}}'
    completed_task
    RULES="$(with_pr_rules "${NO_APPROVAL}" "${APPROVAL}")"
    github_ready
    run pr publish t-1
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(pushed "${BRANCH}")" = "$(git rev-parse HEAD)" ]
}
