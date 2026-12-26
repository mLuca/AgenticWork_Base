#!/usr/bin/env bats
# scripts/agent-flow.sh: `just sync-main` and `just start-task` (spec 0001 §4.3, §5, §8).
# Every test works in its own clone of a local bare origin; `gh` is the stub from stub-gh.bash.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    command -v taskmd >/dev/null || skip "taskmd not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GIT_ASKPASS SSH_ASKPASS

    BARE="${BATS_TEST_TMPDIR}/origin.git"
    SEED="${BATS_TEST_TMPDIR}/seed"   # stands for GitHub: merges land on origin through it
    git init -q --bare -b main "${BARE}"
    git_init "${SEED}"
    cd "${SEED}" || return 1
    git remote add origin "${BARE}"
    mkdir -p tasks/grp .agents/skills/demo
    printf 'demo\n' > .agents/skills/demo/SKILL.md
    printf '.claude/skills\n.worktrees/\n.env\n' > .gitignore
    printf 'v1\n' > code.txt
    task_md t-1 'Add the "Widget": first (of many) things' > tasks/grp/t-1-one.md
    commit_all "init"
    git push -q origin main

    R="${BATS_TEST_TMPDIR}/repo"
    git clone -q "${BARE}" "${R}"
    cd "${R}" || return 1
    R="$(pwd -P)"
    WT="${R}/.worktrees/task-t-1"
    BRANCH=task/t-1-add-the-widget-first-of-many-things
}

flow() { bash "${REPO_ROOT}/scripts/agent-flow.sh" "$@"; }

# task_md <id> <title> -> a minimal task file on stdout
task_md() {
    printf -- "---\nid: \"%s\"\ntitle: '%s'\nstatus: pending\npriority: high\ndependencies: []\ntouches: []\ntags: []\n---\n\n# Task\n" "$1" "$2"
}

# Land a commit on origin's main that changes code.txt to <text>.
upstream() {
    printf '%s\n' "$1" > "${SEED}/code.txt"
    git -C "${SEED}" commit -q -am "upstream $1"
    git -C "${SEED}" push -q origin main
}

# main equals origin's main, so nothing was committed on it.
assert_main_synced() {
    local want got
    want="$(git -C "${BARE}" rev-parse main)"
    got="$(git -C "${R}" rev-parse refs/heads/main)"
    [ "${got}" = "${want}" ] || fail "main is ${got}, origin has ${want}"
}

assert_skills_link() {
    [ "$(readlink "$1/.claude/skills")" = ../.agents/skills ] || fail "no skills link in $1"
    [ -f "$1/.claude/skills/demo/SKILL.md" ]
}

# origin becomes a private https GitHub repository: a fetch works only when git's credential
# helpers deliver a token, and then reads the local bare repository.
private_origin() {
    git remote set-url origin https://github.com/acme/widgets.git
    REAL_GIT="$(command -v git)"
    FETCH_LOG="${BATS_TEST_TMPDIR}/fetch.log"
    export REAL_GIT FETCH_LOG BARE
    : > "${FETCH_LOG}"
    cat > "${STUB_GH_DIR}/bin/git" <<'STUB'
#!/usr/bin/env bash
n=1
while [[ "${!n:-}" == -* ]]; do
    case "${!n}" in -c | -C) n=$((n + 2)) ;; *) n=$((n + 1)) ;; esac
done
[ "${!n:-}" = fetch ] || exec "${REAL_GIT}" "$@"
printf 'token=%s %s\n' "$([ -n "${GH_TOKEN:-}" ] && echo set || echo unset)" "$*" >> "${FETCH_LOG}"
cred="$(printf 'protocol=https\nhost=github.com\n\n' | "${REAL_GIT}" "${@:1:n-1}" credential fill 2>/dev/null)"
case "${cred}" in
    *password=tok-good*) exec "${REAL_GIT}" -c "url.${BARE}.insteadOf=https://github.com/acme/widgets.git" "$@" ;;
    *password=*) echo "fatal: Authentication failed for 'https://github.com/acme/widgets.git/'" >&2 ;;
    *) echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" >&2 ;;
esac
exit 128
STUB
    chmod +x "${STUB_GH_DIR}/bin/git"
    hash -r
}

# --- sync-main: where main is checked out ----------------------------------------

@test "sync-main: fast-forwards main in the main checkout, without gh or a token" {
    upstream v2
    run flow sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    [ "$(cat code.txt)" = v2 ]
    [ -z "$(git status --porcelain)" ]
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "sync-main: fast-forwards main in another worktree, also when called from a third one" {
    git switch -q -c task/x
    git worktree add -q "${BATS_TEST_TMPDIR}/main wt" main
    git worktree add -q .worktrees/other -b task/other
    upstream v2
    cd .worktrees/other
    run flow sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    [ "$(cat "${BATS_TEST_TMPDIR}/main wt/code.txt")" = v2 ]
    [ "$(cat "${R}/code.txt")" = v1 ]
}

@test "sync-main: updates the ref when main is checked out nowhere, and creates a missing main" {
    git switch -q -c task/x
    upstream v2
    run flow sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    [ "$(cat code.txt)" = v1 ]
    [ "$(git reflog -1 --format=%gs main)" = "sync-main: fast-forward to origin/main" ]
    git branch -q -D main
    run flow sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    [ "$(git reflog -1 --format=%gs main)" = "sync-main: fast-forward to origin/main" ]
}

@test "sync-main: main checked out nowhere is not moved if it changed in the meantime" {
    git switch -q -c task/x
    other="$(git commit-tree -m "someone else" -p main 'main^{tree}')"
    upstream v2
    REAL_GIT="$(command -v git)"
    export REAL_GIT other
    cat > "${STUB_GH_DIR}/bin/git" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != update-ref ] || "${REAL_GIT}" update-ref refs/heads/main "${other}"
exec "${REAL_GIT}" "$@"
STUB
    chmod +x "${STUB_GH_DIR}/bin/git"
    hash -r
    run flow sync-main
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "could not update main"
    [ "$(git rev-parse main)" = "${other}" ]
}

@test "sync-main: a second run changes nothing" {
    upstream v2
    flow sync-main
    run flow sync-main
    [ "${status}" -eq 0 ]
    assert_output_contains "up to date"
    assert_main_synced
}

@test "sync-main: prunes remote branches that are gone" {
    git -C "${SEED}" push -q origin main:task/gone
    git fetch -q origin
    git -C "${SEED}" push -q origin :task/gone
    run flow sync-main
    [ "${status}" -eq 0 ]
    run git rev-parse --verify --quiet refs/remotes/origin/task/gone
    [ "${status}" -ne 0 ]
}

# --- sync-main: refusals ---------------------------------------------------------

@test "sync-main: refuses a diverged main, checked out or not" {
    printf 'local\n' > local.txt
    commit_all "local commit on main"
    before="$(git rev-parse main)"
    upstream v2
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "1 commit(s) that origin/main does not"
    git switch -q -c task/x
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "1 commit(s) that origin/main does not"
    [ "$(git rev-parse main)" = "${before}" ]
}

@test "sync-main: refuses local commits on main even when origin has nothing new" {
    git commit -q --allow-empty -m "local commit on main"
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "1 commit(s) that origin/main does not"
}

@test "sync-main: refuses unstaged and staged tracked changes and names the files" {
    before="$(git rev-parse main)"
    upstream v2
    printf 'edited\n' > code.txt
    printf 'staged\n' > "new file.txt"
    git add "new file.txt"
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "code.txt"
    assert_output_contains "new file.txt"
    [ "$(git rev-parse main)" = "${before}" ]
    [ "$(cat code.txt)" = edited ]
}

@test "sync-main: untracked files are fine unless git would overwrite them" {
    upstream v2
    printf 'x\n' > untracked.txt
    run flow sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    [ -f untracked.txt ]

    printf 'theirs\n' > "${SEED}/untracked.txt"
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m "adds untracked.txt"
    git -C "${SEED}" push -q origin main
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "untracked.txt"
    [ "$(cat untracked.txt)" = x ]
}

@test "sync-main: a main worktree whose directory is missing is reported, not touched" {
    git switch -q -c task/x
    git worktree add -q "${BATS_TEST_TMPDIR}/gone" main
    rm -rf "${BATS_TEST_TMPDIR}/gone"
    upstream v2
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "git worktree prune"
}

@test "sync-main: an unreachable origin is an error with git's message" {
    git remote set-url origin "${BATS_TEST_TMPDIR}/nowhere.git"
    run flow sync-main
    [ "${status}" -eq 1 ]
    assert_output_contains "nowhere.git"
}

# --- sync-main: private remote ---------------------------------------------------

@test "sync-main: a private origin is fetched with the token from .env, which is never shown" {
    upstream v2
    private_origin
    printf 'GH_TOKEN=tok-good\n' > .env
    run bash -x "${REPO_ROOT}/scripts/agent-flow.sh" sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    assert_output_lacks "tok-good"
    run cat "${FETCH_LOG}"
    assert_output_contains "token=set"
    assert_output_lacks "tok-good"
}

@test "sync-main: main checked out nowhere needs only one private fetch" {
    git switch -q -c task/x
    upstream v2
    private_origin
    printf 'GH_TOKEN=tok-good\n' > .env
    run flow sync-main
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_main_synced
    [ "$(grep -c '^token=set' "${FETCH_LOG}")" -eq 1 ] || fail "$(cat "${FETCH_LOG}")"
    [ "$(wc -l < "${FETCH_LOG}")" -eq 2 ]
}

@test "sync-main: a private origin without a token, or with a rejected one, needs the host" {
    private_origin
    run flow sync-main
    [ "${status}" -eq 3 ]
    assert_output_contains "no GH_TOKEN"
    assert_output_contains "git pull --ff-only"
    printf 'GH_TOKEN=tok-bad\n' > .env
    run flow sync-main
    [ "${status}" -eq 3 ]
    assert_output_contains "token invalid or expired"
    assert_output_lacks "tok-bad"
}

# --- start-task ------------------------------------------------------------------

@test "start-task: creates the worktree from a freshly synced main and prints its path last" {
    upstream v2
    run --separate-stderr flow start-task t-1
    [ "${status}" -eq 0 ] || fail "${output}" "${stderr}"
    [ "${output}" = "${WT}" ]
    assert_main_synced
    [ "$(git -C "${WT}" symbolic-ref --short HEAD)" = "${BRANCH}" ]
    [ "$(git -C "${WT}" rev-parse HEAD)" = "$(git rev-parse main)" ]
    assert_skills_link "${WT}"
    [ -z "$(git -C "${WT}" status --porcelain)" ]
    [ "$(git symbolic-ref --short HEAD)" = main ]
}

@test "start-task: reads the task from main, whatever the calling checkout has" {
    git switch -q -c task/x
    git rm -q -r tasks
    commit_all "no tasks here"
    git worktree add -q .worktrees/other -b task/other
    cd .worktrees/other
    run --separate-stderr flow start-task t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "${WT}" ]
}

@test "start-task: an explicit base is used, without tracking it" {
    git -C "${SEED}" switch -q -c dependabot/x
    printf 'bump\n' > "${SEED}/code.txt"
    git -C "${SEED}" commit -q -am bump
    git -C "${SEED}" push -q origin dependabot/x
    run --separate-stderr flow start-task t-1 origin/dependabot/x
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(cat "${WT}/code.txt")" = bump ]
    run git -C "${WT}" rev-parse --abbrev-ref '@{upstream}'
    [ "${status}" -ne 0 ]
}

@test "start-task: an unknown base or task id is refused and creates nothing" {
    run flow start-task t-1 origin/nope
    [ "${status}" -eq 1 ]
    assert_output_contains "base 'origin/nope' not found"
    # An id must match exactly: no fuzzy, title or file-name match, no path tricks.
    for id in t-9 t- t-1-one t-1-one.md 'Add the "Widget": first (of many) things' ../t-1 --help; do
        run flow start-task "${id}"
        [ "${status}" -eq 1 ] || fail "${id}: ${output}"
    done
    [ ! -e .worktrees ]
    [ "$(git branch --format='%(refname:short)')" = main ]
}

@test "start-task: a second run reuses the worktree with its work and repairs the link" {
    flow start-task t-1
    git -C "${WT}" commit -q --allow-empty -m work
    printf 'wip\n' > "${WT}/code.txt"
    rm "${WT}/.claude/skills"
    head="$(git -C "${WT}" rev-parse HEAD)"
    run --separate-stderr flow start-task t-1 origin/main
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "${WT}" ]
    [[ "${stderr}" == *"ignoring base 'origin/main'"* ]] || fail "${stderr}"
    [ "$(git -C "${WT}" rev-parse HEAD)" = "${head}" ]
    [ "$(cat "${WT}/code.txt")" = wip ]
    assert_skills_link "${WT}"
}

@test "start-task: attaches a worktree to an existing branch, also one with another slug" {
    git switch -q -c task/t-1-older-title
    git commit -q --allow-empty -m work
    head="$(git rev-parse HEAD)"
    git switch -q main
    run --separate-stderr flow start-task t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(git -C "${WT}" symbolic-ref --short HEAD)" = task/t-1-older-title ]
    [ "$(git -C "${WT}" rev-parse HEAD)" = "${head}" ]
}

@test "start-task: continues a branch that exists only on origin" {
    git -C "${SEED}" switch -q -c "${BRANCH}"
    git -C "${SEED}" commit -q --allow-empty -m "pushed work"
    git -C "${SEED}" push -q origin "${BRANCH}"
    run --separate-stderr flow start-task t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(git -C "${WT}" log -1 --format=%s)" = "pushed work" ]
}

@test "start-task: refuses when the branch is checked out elsewhere" {
    git worktree add -q "${BATS_TEST_TMPDIR}/elsewhere" -b "${BRANCH}"
    run flow start-task t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "/elsewhere"
    [ ! -e "${WT}" ]
}

@test "start-task: refuses two branches for the task, and a worktree path on another branch" {
    git branch task/t-1-a
    git branch task/t-1-b
    run flow start-task t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "task/t-1-a"
    assert_output_contains "task/t-1-b"
    git branch -q -D task/t-1-a task/t-1-b
    git worktree add -q "${WT}" -b task/unrelated
    run flow start-task t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "${WT}"
    [ "$(git -C "${WT}" symbolic-ref --short HEAD)" = task/unrelated ]
    run git rev-parse --verify --quiet "refs/heads/${BRANCH}"
    [ "${status}" -ne 0 ]
}

@test "start-task: a failing skills link warns and still succeeds" {
    printf '#!/bin/sh\necho "ln: Operation not permitted" >&2\nexit 1\n' > "${STUB_GH_DIR}/bin/ln"
    chmod +x "${STUB_GH_DIR}/bin/ln"
    run --separate-stderr flow start-task t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "${WT}" ]
    [[ "${stderr}" == *"WARNING: could not create"*"Operation not permitted"* ]] || fail "${stderr}"
    [ "$(git -C "${WT}" symbolic-ref --short HEAD)" = "${BRANCH}" ]
}

@test "start-task: stops when sync-main refuses" {
    printf 'edited\n' > code.txt
    run flow start-task t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "code.txt"
    [ ! -e "${WT}" ]
}

@test "start-task: long titles give a bounded slug cut at a word" {
    task_md t-2 'Add just sync-main and just start-task (container-side main fast-forward and per-task worktrees)' > "${SEED}/tasks/grp/t-2.md"
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m "t-2"
    git -C "${SEED}" push -q origin main
    flow start-task t-2
    [ "$(git -C .worktrees/task-t-2 symbolic-ref --short HEAD)" = task/t-2-add-just-sync-main-and-just-start-task-container ]
}

# --- start-task --offline --------------------------------------------------------

@test "start-task --offline: creates the worktree without fetching and warns about freshness" {
    upstream v2
    private_origin
    before="$(git rev-parse main)"
    run --separate-stderr flow start-task --offline t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "${WT}" ]
    [[ "${stderr}" == *"WARNING"*"git pull --ff-only"* ]] || fail "${stderr}"
    [ ! -s "${FETCH_LOG}" ]
    [ "$(git rev-parse main)" = "${before}" ]
    [ "$(git -C "${WT}" symbolic-ref --short HEAD)" = "${BRANCH}" ]
    [ "$(git -C "${WT}" rev-parse HEAD)" = "${before}" ]
    assert_skills_link "${WT}"
}

@test "start-task --offline: works from the main checkout, also when called from elsewhere" {
    git switch -q -c task/x
    git worktree add -q "${BATS_TEST_TMPDIR}/linked" -b task/other
    mkdir -p sub/dir
    for dir in sub/dir "${BATS_TEST_TMPDIR}/linked"; do
        run --separate-stderr bash -c 'cd "$1" && bash "${REPO_ROOT}/scripts/agent-flow.sh" start-task --offline t-1' _ "${dir}"
        [ "${status}" -eq 0 ] || fail "from ${dir}: ${stderr}"
        [ "${output}" = "${WT}" ] || fail "from ${dir}: ${output}"
        [ ! -e "${dir}/.worktrees" ]
        git worktree remove --force "${WT}"
        git branch -q -D "${BRANCH}"
    done
}

@test "start-task --offline: refuses without a local main and creates nothing" {
    git switch -q -c task/x
    git branch -q -D main
    run flow start-task --offline t-1
    [ "${status}" -eq 1 ]
    assert_output_contains "no local 'main'"
    [ ! -e .worktrees ]
    run git rev-parse --verify --quiet refs/heads/main
    [ "${status}" -ne 0 ]
}

@test "start-task: never goes offline by itself" {
    private_origin
    run flow start-task t-1
    [ "${status}" -eq 3 ]
    assert_output_contains "git pull --ff-only"
    [ ! -e "${WT}" ]
}

# --- recipes ---------------------------------------------------------------------

@test "just recipes: pass arguments, stdout and exit codes through" {
    command -v just >/dev/null || skip "just not installed"
    mkdir -p "${SEED}/scripts"
    cp "${REPO_ROOT}/justfile" "${SEED}/"
    cp "${REPO_ROOT}"/scripts/agent-*.sh "${SEED}/scripts/"
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m "recipes"
    git -C "${SEED}" push -q origin main main~1:refs/heads/task/base
    git pull -q --ff-only
    for args in "t-1" "t-1 origin/task/base" "--offline t-1" "--offline t-1 origin/task/base"; do
        # shellcheck disable=SC2086 # split on purpose
        run --separate-stderr just start-task ${args}
        [ "${status}" -eq 0 ] || fail "${args}: ${stderr}"
        [ "${output}" = "${WT}" ] || fail "${args}: ${output}"
        want=main
        [[ "${args}" != *origin/* ]] || want=origin/task/base
        [ "$(git -C "${WT}" rev-parse HEAD)" = "$(git rev-parse "${want}")" ] || fail "${args}: wrong base"
        git worktree remove --force "${WT}"
        git branch -q -D "${BRANCH}"
    done
    cd / # just changes to the justfile's directory
    run --separate-stderr just --justfile "${R}/justfile" start-task --offline t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "${WT}" ]
    cd "${R}"
    private_origin
    run just sync-main
    [ "${status}" -eq 3 ] || fail "${output}"
    run just start-task
    [ "${status}" -ne 0 ]
}

@test "usage: unknown commands and missing arguments fail" {
    for args in "" "nope" "start-task" "start-task --offline" "start-task t-1 main extra" "sync-main extra"; do
        # shellcheck disable=SC2086 # split on purpose
        run flow ${args}
        [ "${status}" -eq 1 ] || fail "'${args}': ${output}"
        assert_output_contains "usage"
    done
}
