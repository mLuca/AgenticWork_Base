#!/usr/bin/env bats
# scripts/agent-flow.sh: `just sync-main`, `just start-task`, `just pick` and `just cleanup-merged`
# (spec 0001 §4.3, §4.6, §5, §8).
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

@test "start-task: does not take the branch of a task whose id starts with this one" {
    task_md t-1-b 'Another' > "${SEED}/tasks/grp/t-1-b.md"
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m "t-1-b"
    git -C "${SEED}" push -q origin main main:refs/heads/task/t-1-b-slug
    run --separate-stderr flow start-task t-1
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(git -C "${WT}" symbolic-ref --short HEAD)" = "${BRANCH}" ]
    run --separate-stderr flow start-task t-1-b
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(git -C "${output}" symbolic-ref --short HEAD)" = task/t-1-b-slug ]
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

# --- pick ------------------------------------------------------------------------

# write_task <id> <priority> [<touches>] [<tags>] [<dependencies>] [<status>]
# Write tasks/grp/<id>.md in the current directory; the lists are YAML flow list bodies.
write_task() {
    mkdir -p tasks/grp
    printf -- '---\nid: "%s"\ntitle: "Task %s"\npriority: %s\ntouches: [%s]\ntags: [%s]\ndependencies: [%s]\nstatus: %s\n---\n\n# Task\n' \
        "$1" "$1" "$2" "${3:-}" "${4:-}" "${5:-}" "${6:-pending}" > "tasks/grp/$1.md"
}

# Replace origin's tasks: every argument holds the arguments of one write_task call, quoted for the shell.
seed_tasks() {
    local spec
    rm -rf "${SEED}/tasks"
    for spec in "$@"; do
        (cd "${SEED}" && eval "write_task ${spec}")
    done
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m tasks
    git -C "${SEED}" push -q origin main
}

# in_flight <branch> [<write_task arguments>]: a branch in the caller's repository, cut from the
# current origin/main, optionally with its own version of a task file.
in_flight() {
    git fetch -q origin
    git worktree add -q --no-track -b "$1" "${BATS_TEST_TMPDIR}/wt" origin/main
    if [ "$#" -gt 1 ]; then
        (cd "${BATS_TEST_TMPDIR}/wt" && write_task "${@:2}" && commit_all "claim")
    fi
    git worktree remove --force "${BATS_TEST_TMPDIR}/wt"
}

# prs <head>[:fork]... -> the answer of `gh pr list`
prs() {
    local head sep="" out="["
    for head in "$@"; do
        out+="${sep}{\"headRefName\":\"${head%:fork}\",\"isCrossRepository\":$([[ "${head}" == *:fork ]] && echo true || echo false)}"
        sep=,
    done
    printf '%s]\n' "${out}"
}

PR_CALL='pr list *acme/widgets*'

with_token() {
    private_origin
    printf 'GH_TOKEN=tok-good\n' > .env
}

# assert_pick <id>: the last `run --separate-stderr` picked <id> and printed nothing else on stdout.
assert_pick() {
    [ "${status}" -eq 0 ] || fail "exit ${status}" "${output}" "${stderr}"
    [ "${output}" = "$1" ] || fail "picked '${output}', expected '$1'" "${stderr}"
}

# assert_idle <reason>: exit 2, an empty stdout and the reason on stderr.
assert_idle() {
    [ "${status}" -eq 2 ] || fail "exit ${status}" "${output}" "${stderr}"
    [ -z "${output}" ] || fail "stdout: ${output}"
    [[ "${stderr}" == *"$1"* ]] || fail "expected '$1' in:" "${stderr}"
}

@test "pick: prints the id of the highest-priority unblocked pending task on a freshly synced main" {
    seed_tasks 't-2 medium' 't-3 critical "" "" t-2' 't-4 critical' 't-5 critical "" "" "" completed'
    run --separate-stderr flow pick
    assert_pick t-4
    assert_main_synced
    [ "$(git worktree list | wc -l)" -eq 1 ]
}

@test "pick: walks past any number of filtered tasks" {
    seed_tasks h-{1..12}' high "" human' 't-9 low'
    run --separate-stderr flow pick
    assert_pick t-9
}

@test "pick: skips human tasks, and names them when nothing else is left" {
    seed_tasks 't-1 high "" human' 't-2 low'
    run --separate-stderr flow pick
    assert_pick t-2
    seed_tasks 't-1 high "" human' 't-2 low "" human' 't-3 high "" "" t-1'
    run --separate-stderr flow pick
    assert_idle "next step needs the human: t-1, t-2"
}

@test "pick: skips a task with a local branch, whatever its slug" {
    seed_tasks 't-1 high' 't-10 medium' 't-2 low'
    in_flight task/t-1-any-slug
    run --separate-stderr flow pick
    assert_pick t-10
}

@test "pick: skips a task whose branch exists only on origin" {
    seed_tasks 't-1 high' 't-2 low'
    git -C "${SEED}" push -q origin main:refs/heads/task/t-1-elsewhere
    run --separate-stderr flow pick
    assert_pick t-2
}

@test "pick: skips a task with an open PR even without a branch, and tasks that overlap it" {
    seed_tasks 't-1 high src/' 't-2 medium src/a.txt' 't-3 low docs/'
    with_token
    stub_gh_respond "${PR_CALL}" "$(prs task/t-1-x)"
    run --separate-stderr flow pick
    assert_pick t-3
}

@test "pick: overlap is path-prefix-aware in both directions" {
    seed_tasks 't-1 high "scripts/, docs/a.md"' 't-2 medium scripts/x.sh' 't-3 medium docs/' \
        't-4 medium docs/a.md' 't-5 medium ./scripts' 't-6 low "scripts-old/, docs/a.md.txt, script"'
    in_flight task/t-1-x
    run --separate-stderr flow pick
    assert_pick t-6
    for id in t-2 t-3 t-4 t-5; do
        [[ "${stderr}" == *"Skipping ${id}: "*task/t-1-x* ]] || fail "${id}:" "${stderr}"
    done
}

@test "pick: an in-flight task's touches are read from its branch, not from main" {
    seed_tasks 't-1 high src/' 't-2 medium src/' 't-3 low docs/'
    in_flight task/t-1-x t-1 high docs/ "" "" in-progress
    run --separate-stderr flow pick
    assert_pick t-2
    # The same for a branch that exists only on origin.
    git push -q origin task/t-1-x
    git branch -q -D task/t-1-x
    run --separate-stderr flow pick
    assert_pick t-2
}

@test "pick: a branch belongs to the task with the longest matching id" {
    seed_tasks 't-2 critical src/' 't-1-b high src/' 't-1 medium docs/'
    in_flight task/t-1-b-slug
    run --separate-stderr flow pick
    assert_pick t-1
    for id in t-2 t-1-b; do
        [[ "${stderr}" == *"Skipping ${id}: "*task/t-1-b-slug* ]] || fail "${id}:" "${stderr}"
    done
    in_flight task/t-1-slug
    run --separate-stderr flow pick
    assert_idle "no eligible task"
}

@test "pick: the longest id counts even if the branch is older than that task" {
    seed_tasks 't-1 medium docs/'
    in_flight task/t-1-b-slug
    seed_tasks 't-2 critical src/' 't-1-b high src/' 't-1 medium docs/'
    run --separate-stderr flow pick
    assert_pick t-1
}

@test "pick: a pushed branch is examined once" {
    in_flight task/spike
    git push -q origin task/spike
    run --separate-stderr flow pick
    assert_pick t-1
    [ "$(grep -c 'no task found for task/spike' <<<"${stderr}")" -eq 1 ] || fail "${stderr}"
}

@test "pick: main's .taskmd.yaml decides the order" {
    printf 'phases:\n  - id: now\n  - id: later\n' > "${SEED}/.taskmd.yaml"
    seed_tasks 't-1 high' 't-2 low'
    sed -i '2i phase: later' "${SEED}/tasks/grp/t-1.md"
    sed -i '2i phase: now' "${SEED}/tasks/grp/t-2.md"
    git -C "${SEED}" commit -q -am phases
    git -C "${SEED}" push -q origin main
    run --separate-stderr flow pick
    assert_pick t-2
}

@test "pick: overlapping tasks are not eligible, which is reported as such" {
    seed_tasks 't-1 high src/' 't-2 medium src/'
    in_flight task/t-1-x
    run --separate-stderr flow pick
    assert_idle "no eligible task"
}

@test "pick: the leftover branch of a task that is completed on main blocks nothing" {
    seed_tasks 't-1 high src/'
    in_flight task/t-1-x t-1 high src/ "" "" in-progress
    seed_tasks 't-1 high src/ approved "" completed' 't-2 medium src/'
    run --separate-stderr flow pick
    assert_pick t-2
}

@test "pick: a task branch without a known task is reported and does not stop it" {
    seed_tasks 't-1 high src/'
    in_flight task/spike
    git switch -q --orphan task/zz-empty
    git commit -q --allow-empty -m "no tasks directory"
    git switch -q main
    run --separate-stderr flow pick
    assert_pick t-1
    [[ "${stderr}" == *task/spike* && "${stderr}" == *task/zz-empty* ]] || fail "${stderr}"
}

@test "pick: only template-maintenance tasks where main has .agentic-template" {
    seed_tasks '001 critical' 'tpl-1 low "" template-maintenance'
    run --separate-stderr flow pick
    assert_pick 001
    : > "${SEED}/.agentic-template"
    seed_tasks '001 critical' 'tpl-1 low "" template-maintenance'
    run --separate-stderr flow pick
    assert_pick tpl-1
    seed_tasks '001 critical' '002 high "" human'
    run --separate-stderr flow pick
    assert_idle "no eligible task"
}

@test "pick: stops while 2 agent PRs are open" {
    seed_tasks 't-1 high' 't-2 low'
    with_token
    stub_gh_respond "${PR_CALL}" "$(prs task/a-1-x plan/p task/a-2-y)"
    run --separate-stderr flow pick
    assert_idle "2 agent PRs open; waiting for a merge"
}

# Land <json> as .agenticwork.json on origin's main.
upstream_config() {
    printf '%s\n' "$1" > "${SEED}/.agenticwork.json"
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m config
    git -C "${SEED}" push -q origin main
}

@test "pick: the limit is pr.max_open of the freshly synced main" {
    seed_tasks 't-1 high' 't-2 low'
    upstream_config '{"pr": {"max_open": 1}}' # not fetched yet
    with_token
    stub_gh_respond --once "${PR_CALL}" "$(prs task/a-1-x)"
    stub_gh_respond --once "${PR_CALL}" "$(prs)"
    stub_gh_respond "${PR_CALL}" "$(prs task/a-1-x task/a-2-y)"
    run --separate-stderr flow pick
    assert_idle "waiting for a merge"
    run --separate-stderr flow pick
    assert_pick t-1
    upstream_config '{"pr": {"max_open": 3}}'
    run --separate-stderr flow pick
    assert_pick t-1
}

@test "pick: an invalid config on main stops it" {
    upstream_config '{"pr": {"max_opne": 1}}'
    with_token
    stub_gh_respond "${PR_CALL}" "$(prs)"
    run --separate-stderr flow pick
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
    [ -z "${output}" ]
    [[ "${stderr}" == *"max_opne"* ]] || fail "${stderr}"
}

@test "pick: at tier 0 no token is used, so it goes by the branches alone" {
    seed_tasks 't-1 high' 't-2 low'
    upstream_config '{"github": {"tier": 0}}'
    in_flight task/t-1-x
    printf 'GH_TOKEN=tok-good\n' > .env
    stub_gh_respond "${PR_CALL}" "$(prs task/a-1-x task/a-2-y)"
    GH_TOKEN=tok-good run --separate-stderr flow pick
    assert_pick t-2
    [[ "${stderr}" == *"declares tier 0"*"pen PRs could not be counted"* && "${stderr}" != *"GH_TOKEN"* ]] || fail "${stderr}"
    [ ! -s "${STUB_GH_LOG}" ]
    # A private origin then needs the host, although there is a token.
    private_origin
    GH_TOKEN=tok-good run --separate-stderr flow pick
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${stderr}"
    [[ "${stderr}" == *"declares tier 0"*"    git pull --ff-only"* ]] || fail "${stderr}"
    ! grep '^token=set' "${FETCH_LOG}" || fail "git got the token"
}

@test "pick: at tier 1 a private origin is fetched and open PRs are counted" {
    seed_tasks 't-1 high' 't-2 low'
    upstream_config '{"github": {"tier": 1}}'
    with_token
    stub_gh_respond --once "${PR_CALL}" "$(prs task/a-1-x task/a-2-y)"
    stub_gh_respond "${PR_CALL}" "$(prs task/t-1-x)"
    run --separate-stderr flow pick
    assert_idle "2 agent PRs open"
    run --separate-stderr flow pick
    assert_pick t-2
}

@test "pick: plan, fix, Dependabot, human and fork PRs do not count, and forks claim nothing" {
    seed_tasks 't-1 high' 't-2 low'
    with_token
    stub_gh_respond "${PR_CALL}" "$(prs task/a-1-x plan/p fix/f dependabot/docker/x my-task/x task/t-1-x:fork task/b:fork)"
    run --separate-stderr flow pick
    assert_pick t-1
    [[ "${stderr}" != *"could not be counted"* ]] || fail "${stderr}"
    # The default page of 30 PRs could hide agent PRs.
    grep -qE -- '--limit [0-9]{3,}' "${STUB_GH_LOG}"
}

@test "pick: without a token it uses branches only and says that PRs were not counted" {
    seed_tasks 't-1 high' 't-2 low'
    in_flight task/t-1-x
    run --separate-stderr flow pick
    assert_pick t-2
    [[ "${stderr}" == *"open PRs could not be counted"* ]] || fail "${stderr}"
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "pick: a rejected token falls back to branches, any other API failure is an error" {
    seed_tasks 't-1 high'
    with_token
    stub_gh_respond --once --rc 1 --stderr "gh: Bad credentials (HTTP 401)" "${PR_CALL}"
    stub_gh_respond --once --rc 1 --stderr "gh: Server Error (HTTP 502)" "${PR_CALL}"
    stub_gh_respond "${PR_CALL}" '{"message":"odd"}'
    run --separate-stderr flow pick
    assert_pick t-1
    [[ "${stderr}" == *"token invalid or expired"*"open PRs could not be counted"* ]] || fail "${stderr}"
    for want in "HTTP 502" "unexpected answer"; do
        run --separate-stderr flow pick
        [ "${status}" -eq 1 ] || fail "exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [[ "${stderr}" == *"${want}"* ]] || fail "${stderr}"
    done
}

@test "pick: stops when sync-main cannot fetch" {
    private_origin
    run --separate-stderr flow pick
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
}

@test "pick --offline: picks from main as it is, without fetching, from any directory" {
    seed_tasks 't-2 low'
    private_origin
    git worktree add -q "${BATS_TEST_TMPDIR}/linked" -b task/other
    mkdir sub
    for dir in sub "${BATS_TEST_TMPDIR}/linked"; do
        run --separate-stderr bash -c 'cd "$1" && bash "${REPO_ROOT}/scripts/agent-flow.sh" pick --offline' _ "${dir}"
        assert_pick t-1
        [[ "${stderr}" == *"WARNING"*"git pull --ff-only"* ]] || fail "${stderr}"
    done
    [ ! -s "${FETCH_LOG}" ]
}

@test "pick --offline: still honours the PR limit, but works when GitHub is unreachable" {
    with_token
    stub_gh_respond --once "${PR_CALL}" "$(prs task/a-1-x task/a-2-y)"
    stub_gh_respond --rc 1 --stderr "error connecting to api.github.com" "${PR_CALL}"
    run --separate-stderr flow pick --offline
    assert_idle "2 agent PRs open"
    run --separate-stderr flow pick --offline
    assert_pick t-1
    [[ "${stderr}" == *"open PRs could not be counted"* ]] || fail "${stderr}"
}

@test "pick --offline: refuses without a local main" {
    git switch -q -c task/x
    git branch -q -D main
    run --separate-stderr flow pick --offline
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"no local 'main'"* ]] || fail "${stderr}"
}

# --- settings for a newer reader (tpl-075) ----------------------------------------

# From here on the repository has its own scripts, as a project does, and the tests run those: own_scripts
# puts them on main, here and on origin.
own_scripts() {
    command -v just >/dev/null || skip "just not installed"
    mkdir -p "${SEED}/scripts"
    cp "${REPO_ROOT}/justfile" "${SEED}/"
    cp "${REPO_ROOT}"/scripts/{agent-*,task-workflow}.sh "${SEED}/scripts/"
    land "scripts"
    git pull -q --ff-only
}

# land <subject>: commit everything in the seed and put it on origin's main.
land() {
    git -C "${SEED}" add -A
    git -C "${SEED}" commit -q -m "$1"
    git -C "${SEED}" push -q origin main
}

# A merge that adds pr.new_key to the settings, together with the reader that knows it.
land_new_key() {
    teach_reader "${SEED}/scripts/agent-config.sh"
    printf '%s\n' "${1:-{\"pr\": {\"new_key\": true\}\}}" > "${SEED}/.agenticwork.json"
    land "new key"
}

# Something else, such as an editor, has already fetched it.
fetched_elsewhere() { git fetch -q "${BARE}" +main:refs/remotes/origin/main; }

@test "newer settings: sync-main works in a public and in a private repository after another program fetched them" {
    own_scripts
    printf 'GH_TOKEN=tok-good\n' > .env
    old="$(git rev-parse main)"
    land_new_key
    for origin in public private; do
        git reset -q --hard "${old}"
        fetched_elsewhere
        [ "${origin}" = public ] || private_origin
        ! bash scripts/agent-config.sh get pr.max_open || fail "the old reader accepts the new key"
        run just sync-main
        [ "${status}" -eq 0 ] || fail "${origin}: exit ${status}" "${output}"
        assert_main_synced
        run just sync-main
        [ "${status}" -eq 0 ] || fail "${origin}, again: exit ${status}" "${output}"
    done
    grep -q '^token=set' "${FETCH_LOG}"
}

@test "newer settings: sync-main in a private repository without a local main offers a way out that works" {
    own_scripts
    printf 'GH_TOKEN=tok-good\n' > .env
    git switch -q -c task/x
    git branch -q -D main
    land_new_key
    fetched_elsewhere
    private_origin
    run just sync-main
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains '"pr.new_key": unknown key'
    ! grep '^token=set' "${FETCH_LOG}" || fail "git got the token"
    command="$(way_out)"
    [ "$(wc -l <<<"${command}")" -eq 1 ] || fail "${output}"
    run bash -c "${command}"
    [ "${status}" -eq 0 ] || fail "${command}: exit ${status}" "${output}"
    assert_main_synced
    [ "$(git symbolic-ref --short HEAD)" = task/x ]
}

@test "newer settings: pick goes on with the scripts that its sync brought, from any worktree and for any origin" {
    own_scripts
    old="$(git rev-parse main)"
    git worktree add -q -b fix/other "${BATS_TEST_TMPDIR}/other tree" main
    land_new_key
    for case in public private-fetched linked-worktree; do
        git reset -q --hard "${old}"
        git update-ref refs/remotes/origin/main "${old}"
        [ "${case}" != private-fetched ] || { fetched_elsewhere; with_token; stub_gh_respond "${PR_CALL}" "$(prs)"; }
        [ "${case}" != linked-worktree ] || cd "${BATS_TEST_TMPDIR}/other tree" # still private
        run --separate-stderr just pick
        assert_pick t-1
        assert_main_synced
        [ "$(grep -c 'New scripts' <<<"${stderr}")" -eq 1 ] || fail "${case}:" "${stderr}"
    done
}

@test "pick: restarts at most once, although the new scripts sync again and find newer ones again" {
    own_scripts
    # Every fetch finds another merge that changes the scripts.
    REAL_GIT="$(command -v git)"
    export REAL_GIT SEED
    cat > "${STUB_GH_DIR}/bin/git" <<'STUB'
#!/usr/bin/env bash
case " $* " in
    *" fetch "*)
        echo x >> "${SEED}/../fetches"
        [ "$(wc -l < "${SEED}/../fetches")" -le 5 ] || { echo "endless restart" >&2; exit 1; }
        echo "# $(wc -l < "${SEED}/../fetches")" >> "${SEED}/scripts/agent-gate.sh"
        "${REAL_GIT}" -C "${SEED}" commit -qam "more scripts" && "${REAL_GIT}" -C "${SEED}" push -q origin main ;;
esac
exec "${REAL_GIT}" "$@"
STUB
    chmod +x "${STUB_GH_DIR}/bin/git"
    hash -r
    run --separate-stderr just pick
    assert_pick t-1
    [ "$(wc -l < "${SEED}/../fetches")" -eq 2 ] || fail "$(wc -l < "${SEED}/../fetches") syncs" "${stderr}"
    [ "$(grep -c 'New scripts' <<<"${stderr}")" -eq 1 ] || fail "${stderr}"
    # The next one starts afresh, and a sync that brings no scripts restarts nothing.
    run --separate-stderr just pick
    [ "$(wc -l < "${SEED}/../fetches")" -eq 4 ] || fail "${stderr}"
    rm "${STUB_GH_DIR}/bin/git"
    hash -r
    git pull -q --ff-only
    upstream v2
    run --separate-stderr just pick
    assert_pick t-1
    [[ "${stderr}" != *"New scripts"* ]] || fail "${stderr}"
}

@test "newer settings: pick without main in the main checkout stops with a way out that works" {
    own_scripts
    git switch -q -c human/work
    old="$(git rev-parse main)"
    land_new_key
    for main_in in nowhere "another tree"; do
        [ "${main_in}" = nowhere ] || { git update-ref refs/heads/main "${old}"; git worktree add -q "${BATS_TEST_TMPDIR}/${main_in}" main; }
        run --separate-stderr just pick
        [ "${status}" -eq 1 ] || fail "${main_in}: exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [[ "${stderr}" == *'"pr.new_key": unknown key'* ]] || fail "${stderr}"
        command="$(way_out "${stderr}")"
        run --separate-stderr bash -c "${command}"
        assert_pick t-1
        [ "$(git symbolic-ref --short HEAD)" = human/work ] || fail "the human's branch was switched"
    done
}

@test "newer settings: a typo on main with up-to-date scripts gives only the reader's error" {
    own_scripts
    printf '{"pr": {"typo": 1}}\n' > "${SEED}/.agenticwork.json"
    land "typo"
    git pull -q --ff-only
    run --separate-stderr just pick
    [ "${status}" -eq 1 ]
    [ "$(grep -v '^==> main is ' <<<"${stderr}" | head -n 1)" = 'ERROR: refs/remotes/origin/main:.agenticwork.json: "pr.typo": unknown key' ] || fail "${stderr}"
    [[ "${stderr}" != *"Way out"* && "${stderr}" != *"Cause"* ]] || fail "${stderr}"
}

@test "newer settings: cleanup-merged stops in an outdated main checkout or worktree, and its way out works" {
    own_scripts
    cleanup_setup
    old="$(git rev-parse main)"
    for branch in task/one fix/two; do work "${branch}"; done
    work fix/caller
    github task/one MERGED:task/one
    stub_gh_respond --once 'pr list *--head fix/two *' '[]' # merged only before the second cleanup
    github fix/two MERGED:fix/two
    github fix/caller OPEN:fix/caller
    github_api
    land_new_key
    fetched_elsewhere
    stub_git_fetch_setup
    for from in . .worktrees/caller; do
        git update-ref refs/heads/main "${old}"
        git reset -q --hard
        refs="$(git for-each-ref)"
        run bash -c 'cd "$1" && just cleanup-merged' _ "${from}"
        [ "${status}" -eq 1 ] || fail "${from}: exit ${status}" "${output}"
        assert_output_contains '"pr.new_key": unknown key'
        [ "$(git for-each-ref)" = "${refs}" ] || fail "${from}: a ref changed"
        [ -d .worktrees/two ] || fail "${from}: a worktree was removed"
        command="$(way_out)"
        [ "${from}" != . ] || { [ "${command}" = "cd ${R} && just sync-main" ] || fail "${output}"; }
        # In the main checkout it only syncs, and the same command has to work then.
        [ "${from}" != . ] || command+=" && just cleanup-merged"
        run bash -c 'cd "$1" && eval "$2"' _ "${from}" "${command}"
        [ "${status}" -eq 0 ] || fail "${from}: ${command}: exit ${status}" "${output}"
        assert_main_synced
        merged=task/one
        [ "${from}" = . ] || merged=fix/two
        assert_gone "${merged}"
        assert_kept fix/caller
    done
}

# --- recipes ---------------------------------------------------------------------

# --- cleanup-merged --------------------------------------------------------------

# main is protected, origin is GitHub (pushes land in $BARE), a token is there, and the Reviewer clone
# is a clone of $R, as herdr-start makes it.
cleanup_setup() {
    export AGENTIC_WORK_CONTAINER=1 REVIEW_CLONE="${BATS_TEST_TMPDIR}/review"
    git tag keep-me
    git push -q origin keep-me
    git remote set-url origin https://github.com/acme/widgets.git
    stub_git_push_setup "${BARE}"
    printf 'GH_TOKEN=tok-good\n' > .env
}

RULES='[{"type":"pull_request"},{"type":"non_fast_forward"},{"type":"deletion"},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Completed tasks carry the approved tag"}]}}]'

# work <branch>: a pushed branch with one commit in the worktree .worktrees/<last part of the name>.
work() {
    git worktree add -q -b "$1" "${R}/.worktrees/${1##*/}" main 2>/dev/null
    printf '%s\n' "$1" > "${R}/.worktrees/${1##*/}/work.txt"
    git -C "${R}/.worktrees/${1##*/}" add work.txt
    git -C "${R}/.worktrees/${1##*/}" commit -q -m "work on $1"
    "${STUB_GIT_REAL}" push -q "${BARE}" "$1"
    git update-ref "refs/remotes/origin/$1" "$1"
}

# github <branch> [<state>:<sha>[:<base>[:fork]]]...: the PRs that GitHub has for a branch.
github() {
    local branch="$1" pr state sha base fork n=10 json="[]"
    shift
    for pr in "$@"; do
        IFS=: read -r state sha base fork <<<"${pr}"
        n=$((n + 1))
        json="$(jq -c --arg s "${state}" --arg h "$(git rev-parse "${sha}")" --arg b "${base:-main}" --arg f "${fork:-}" --argjson n "${n}" \
            '. + [{number: $n, state: $s, headRefOid: $h, baseRefName: $b, isCrossRepository: ($f == "fork")}]' <<<"${json}")"
    done
    stub_gh_respond "pr list *--head ${branch} *" "${json}"
}

# The rest of the API; call it after the branches exist on origin.
github_api() {
    local ref
    while read -r ref; do
        stub_gh_respond "api *git/matching-refs/${ref#refs/}" \
            "$(git -C "${BARE}" for-each-ref --format='%(refname) %(objectname)' "${ref}*" | jq -Rnc '[inputs | split(" ") | {ref: .[0], object: {sha: .[1]}}]')"
    done < <({ git -C "${BARE}" for-each-ref --format='%(refname)' refs/heads; git for-each-ref --format='%(refname)' refs/heads; } | sort -u)
    stub_gh_respond 'api *git/matching-refs/*' '[]'
    stub_gh_respond 'api *rules/branches/main*' "${RULES}"
}

has_branch() { git show-ref --verify --quiet "refs/heads/$1"; }
has_remote() { git -C "${BARE}" show-ref --verify --quiet "refs/heads/$1"; }

assert_gone() {
    ! has_branch "$1" || fail "$1 still exists" "${output}"
    ! has_remote "$1" || fail "$1 still exists on origin" "${output}"
    [ ! -e "${R}/.worktrees/${1##*/}" ] || fail "the worktree of $1 still exists" "${output}"
    ! git worktree list --porcelain | grep -qx "branch refs/heads/$1" || fail "$1 is still registered"
}
assert_kept() {
    has_branch "$1" || fail "$1 was deleted" "${output}"
    has_remote "$1" || fail "$1 was deleted on origin" "${output}"
    [ -d "${R}/.worktrees/${1##*/}" ] || fail "the worktree of $1 was removed" "${output}"
}
# assert_line <removed|kept|skipped> <branch> <text>: a line of the summary.
assert_line() { grep -E "^$1: +$2 " <<<"${output}" | grep -qF -- "$3" || fail "no line '$1: $2 ... $3'" "${output}"; }

@test "cleanup-merged: removes the worktree, branch and remote branch of a merged PR, and nothing else" {
    cleanup_setup
    work task/t-1-one # squash-merged: main never contains its commits
    work plan/p
    work fix/f
    work feature/mine
    github task/t-1-one MERGED:task/t-1-one
    github plan/p MERGED:plan/p
    github fix/f MERGED:fix/f
    github_api
    main="$(git rev-parse main)"
    run --separate-stderr flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${stderr}"
    for b in task/t-1-one plan/p fix/f; do
        assert_gone "${b}"
        assert_line removed "${b}" "#11"
    done
    assert_kept feature/mine
    [ "$(git rev-parse main)" = "${main}" ]
    [ "$(git -C "${BARE}" rev-parse main)" = "${main}" ]
    git rev-parse -q --verify refs/tags/keep-me && git -C "${BARE}" rev-parse -q --verify refs/tags/keep-me
    run cat "${STUB_GIT_LOG}"
    assert_output_lacks force
    [ "$(wc -l <<<"${output}")" -eq 3 ]
    run cat "${STUB_GH_LOG}"
    assert_output_lacks feature/mine
    run --separate-stderr flow cleanup-merged # nothing is left to do
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "$(wc -l < "${STUB_GIT_LOG}")" -eq 3 ]
}

@test "cleanup-merged: a branch that is not at the merged head is skipped with a warning" {
    cleanup_setup
    work task/t-1-one # reused: has a commit the merged PR did not have
    work task/t-2-two # behind: the PR got another commit elsewhere
    github task/t-1-one MERGED:task/t-1-one~1
    git commit-tree -p task/t-2-two -m more 'task/t-2-two^{tree}' > "${BATS_TEST_TMPDIR}/ahead"
    github task/t-2-two "MERGED:$(cat "${BATS_TEST_TMPDIR}/ahead")"
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    for b in task/t-1-one task/t-2-two; do
        assert_kept "${b}"
        assert_line skipped "${b}" "WARNING"
        assert_line skipped "${b}" "$(git rev-parse --short "${b}")"
    done
}

@test "cleanup-merged: keeps branches whose PR is open, closed or missing, or merged elsewhere" {
    cleanup_setup
    for b in open closed none reopened fork stacked; do work "task/${b}"; done
    github task/open OPEN:task/open
    github task/closed CLOSED:task/closed
    github task/none
    github task/reopened MERGED:task/reopened OPEN:task/reopened
    github task/fork MERGED:task/fork:main:fork
    github task/stacked MERGED:task/stacked:task/open
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    for b in open closed none reopened fork stacked; do assert_kept "task/${b}"; done
    assert_line kept task/open "#11 is open"
    assert_line kept task/closed "closed without a merge"
    assert_line kept task/none "no PR"
    assert_line kept task/reopened "#12 is open"
    assert_line kept task/fork "no PR"
    assert_line kept task/stacked "task/open"
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "cleanup-merged: a merged PR counts even next to a closed one or an older merged one" {
    cleanup_setup
    work task/t-1-one
    github task/t-1-one CLOSED:task/t-1-one MERGED:main MERGED:task/t-1-one
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_gone task/t-1-one
    assert_line removed task/t-1-one "#13"
}

@test "cleanup-merged: keeps dirty and locked worktrees with their branches" {
    cleanup_setup
    for b in modified untracked locked; do
        work "task/${b}"
        github "task/${b}" "MERGED:task/${b}"
    done
    github_api
    echo change >> .worktrees/modified/work.txt
    echo new > .worktrees/untracked/new.txt
    git worktree lock .worktrees/locked
    run flow cleanup-merged
    for b in modified untracked locked; do assert_kept "task/${b}"; done
    assert_line kept task/modified "uncommitted"
    assert_line kept task/untracked "uncommitted"
    assert_line kept task/locked "locked"
    [ "${status}" -eq 0 ] || fail "${output}"
    mv .worktrees/locked "${BATS_TEST_TMPDIR}/away" # for example on a drive that is not mounted
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    has_branch task/locked
    assert_line kept task/locked "does not exist here"
}

@test "cleanup-merged: keeps the caller's own worktree, from any directory in it, and the main checkout's branch" {
    cleanup_setup
    work task/t-1-one
    work task/t-1-one-more # the caller's; its path starts like the other one
    work task/main-checkout
    git worktree remove .worktrees/main-checkout
    git switch -q task/main-checkout
    for b in t-1-one t-1-one-more main-checkout; do github "task/${b}" "MERGED:task/${b}"; done
    github_api
    mkdir "${R}/.worktrees/t-1-one-more/ignored" && ln -s "${R}/.worktrees/t-1-one-more" "${BATS_TEST_TMPDIR}/link"
    cd "${BATS_TEST_TMPDIR}/link/ignored"
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    cd "${R}"
    assert_kept task/t-1-one-more
    assert_line kept task/t-1-one-more "current directory"
    assert_gone task/t-1-one
    has_branch task/main-checkout && has_remote task/main-checkout
    assert_line kept task/main-checkout "main checkout"
}

@test "cleanup-merged: a branch without a worktree, or whose worktree directory is gone, is removed" {
    cleanup_setup
    work task/none
    work task/lost
    git worktree remove .worktrees/none
    mv .worktrees/lost "${BATS_TEST_TMPDIR}/moved"
    for b in none lost; do github "task/${b}" "MERGED:task/${b}"; done
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_gone task/none
    assert_gone task/lost
}

@test "cleanup-merged: a remote branch that is gone or has moved on is left alone" {
    cleanup_setup
    work task/gone
    work task/moved
    "${STUB_GIT_REAL}" push -q "${BARE}" :refs/heads/task/gone task/gone:refs/heads/task/gone-too "+main:refs/heads/task/moved"
    for b in gone moved; do github "task/${b}" "MERGED:task/${b}"; done
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_gone task/gone
    has_remote task/gone-too
    has_remote task/moved
    ! has_branch task/moved || fail "${output}"
    assert_output_contains "$(git rev-parse --short main)"
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "cleanup-merged: remote branches are left to the host while main is not protected" {
    cleanup_setup
    work task/t-1-one
    work plan/p
    for b in task/t-1-one plan/p; do github "${b}" "MERGED:${b}"; done
    stub_gh_respond 'api *rules/branches/main*' '[]'
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 3 ] || fail "${output}"
    for b in task/t-1-one plan/p; do
        has_remote "${b}" || fail "${b} was deleted on origin"
        ! has_branch "${b}" || fail "${b} still exists"
        [ "$(grep -c "^    git push origin --delete ${b}$" <<<"${output}")" -eq 1 ] || fail "${output}"
    done
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "cleanup-merged: a failed remote deletion is an error with the command that is left" {
    cleanup_setup
    work task/t-1-one
    github task/t-1-one MERGED:task/t-1-one
    github_api
    stub_git_push_reject 'remote: Internal Server Error'
    run flow cleanup-merged
    [ "${status}" -eq 1 ] || fail "${output}"
    assert_output_contains "git push origin --delete task/t-1-one"
    ! has_branch task/t-1-one || fail "${output}"
}

@test "cleanup-merged: an API failure stops it before anything is removed" {
    cleanup_setup
    work fix/first
    work task/second
    github fix/first MERGED:fix/first
    stub_gh_respond --rc 1 --stderr "HTTP 502" 'pr list *--head task/second *'
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 1 ] || fail "${output}"
    assert_kept fix/first
    assert_kept task/second
}

@test "cleanup-merged: without a usable token removes only branches that origin/main contains" {
    cleanup_setup
    for b in merged squashed fresh; do work "task/${b}"; done
    git worktree add -q -b task/started .worktrees/started main
    git update-ref -d refs/remotes/origin/task/fresh
    # A merge commit on origin/main, as last fetched. Local main is behind.
    git update-ref refs/remotes/origin/main "$(git commit-tree -p main -p task/merged -m merge 'task/merged^{tree}')"
    for mode in none rejected; do
        : > "${STUB_GH_LOG}"
        if [ "${mode}" = none ]; then
            rm .env
        else
            printf 'GH_TOKEN=bad\n' > .env
            stub_gh_respond --rc 1 --stderr "gh: Bad credentials (HTTP 401)" '*'
            git worktree add -q -b task/merged .worktrees/merged refs/remotes/origin/task/merged 2>/dev/null
        fi
        run flow cleanup-merged
        [ "${status}" -eq 3 ] || fail "${mode}: ${output}"
        ! has_branch task/merged || fail "${mode}: ${output}"
        [ ! -e .worktrees/merged ]
        has_remote task/merged
        assert_output_contains "    git push origin --delete task/merged"
        assert_kept task/squashed
        assert_line kept task/squashed "not contained in origin/main"
        has_branch task/started && [ -d .worktrees/started ] # no commits yet, so nothing was merged
        assert_line kept task/started "no commits of its own"
        [ ! -s "${STUB_GIT_LOG}" ]
        [ "${mode}" = rejected ] || [ ! -s "${STUB_GH_LOG}" ]
    done
    # Without a remote branch there is nothing for the host to do.
    rm .env
    git update-ref -d refs/remotes/origin/task/merged
    git branch task/merged "$(git -C "${BARE}" rev-parse task/merged)"
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    ! has_branch task/merged || fail "${output}"
}

# declare_config <json>: main, here and as last synced, gets this .agenticwork.json.
declare_config() {
    printf '%s\n' "$1" > .agenticwork.json
    commit_all "config"
    git update-ref refs/remotes/origin/main main
}

@test "cleanup-merged: at tier 1 GitHub judges, and the remote branches are left to the host" {
    cleanup_setup
    declare_config '{"github": {"tier": 1}}'
    work task/t-1-one # squash-merged: only GitHub knows
    work plan/p
    work fix/open
    for b in task/t-1-one plan/p; do github "${b}" "MERGED:${b}"; done
    github fix/open OPEN:fix/open
    stub_gh_respond --rc 1 --stderr "gh: Upgrade to GitHub Pro (HTTP 403)" 'api *rules/branches/main*'
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "declares tier 1"
    assert_output_lacks "not verified"
    for b in task/t-1-one plan/p; do
        ! has_branch "${b}" || fail "${b} still exists"
        assert_line removed "${b}" "#11"
        has_remote "${b}" || fail "${b} was deleted on origin"
        [ "$(grep -c "^    git push origin --delete ${b}$" <<<"${output}")" -eq 1 ] || fail "${output}"
    done
    assert_kept fix/open
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "cleanup-merged: with merge gate approval, remote branches are deleted only if main requires an approval" {
    cleanup_setup
    declare_config '{"github": {"merge_gate": "approval"}}'
    local ruleset="${REPO_ROOT}/.github/rulesets/approval-main.json" b
    for b in task/t-1-one plan/p; do work "${b}"; github "${b}" "MERGED:${b}"; done
    stub_gh_respond --once 'api *rules/branches/main*' "${RULES}"
    stub_gh_respond 'api *rules/branches/main*' "$(jq -c --argjson rules "${RULES}" '$rules + .rules' "${ruleset}")"
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "just setup-github"
    for b in task/t-1-one plan/p; do
        has_remote "${b}" || fail "${b} was deleted on origin"
        [ "$(grep -c "^    git push origin --delete ${b}$" <<<"${output}")" -eq 1 ] || fail "${output}"
    done
    [ ! -s "${STUB_GIT_LOG}" ]
    # The branches come back, and now main has the rule.
    for b in task/t-1-one plan/p; do git worktree add -q -b "${b}" ".worktrees/${b##*/}" "refs/remotes/origin/${b}" 2>/dev/null; done
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "exit ${status}" "${output}"
    for b in task/t-1-one plan/p; do assert_gone "${b}"; done
}

@test "cleanup-merged: at tier 0 only ancestry counts, although there is a token" {
    cleanup_setup
    declare_config '{"github": {"tier": 0}}'
    work task/merged
    work task/squashed
    git update-ref refs/remotes/origin/main "$(git commit-tree -p main -p task/merged -m merge 'task/merged^{tree}')"
    # The merge commit's tree has to keep the declared tier.
    git show refs/remotes/origin/main:.agenticwork.json | grep -q '"tier": 0'
    stub_gh_respond '*' '[]'
    GH_TOKEN=tok-good run flow cleanup-merged
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "declares tier 0"
    assert_output_lacks "GH_TOKEN"
    assert_line removed task/merged "contained in origin/main"
    assert_output_contains "    git push origin --delete task/merged"
    assert_kept task/squashed
    [ ! -s "${STUB_GH_LOG}" ]
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "cleanup-merged: an invalid config on main stops it before anything is removed" {
    cleanup_setup
    declare_config '{"github": {"tier": 9}}'
    work task/t-1-one
    github task/t-1-one MERGED:task/t-1-one
    github_api
    run flow cleanup-merged
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains '"github.tier"'
    assert_kept task/t-1-one
}

@test "cleanup-merged: prunes the Reviewer clone, but not the branch it has checked out" {
    cleanup_setup
    for b in merged current open; do
        work "task/${b}"
        github "task/${b}" "$([ "${b}" = open ] && echo OPEN || echo MERGED):task/${b}"
    done
    github_api
    git clone -q "${R}" "${REVIEW_CLONE}"
    git -C "${REVIEW_CLONE}" branch -q task/merged origin/task/merged
    git -C "${REVIEW_CLONE}" branch -q task/open origin/task/open
    git -C "${REVIEW_CLONE}" switch -q task/current
    git -C "${REVIEW_CLONE}" branch -q --no-track local-only
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(git -C "${REVIEW_CLONE}" for-each-ref --format='%(refname:short)' refs/heads | paste -sd' ')" = "local-only main task/current task/open" ]
    ! git -C "${REVIEW_CLONE}" rev-parse -q --verify refs/remotes/origin/task/merged || fail "${output}"
    [[ "${output}" == *"${REVIEW_CLONE}"*"task/current"* ]] || fail "${output}"
}

@test "cleanup-merged: a missing Reviewer clone is fine, and one of another repository is not touched" {
    cleanup_setup
    default=/tmp/herdr-review/repo
    REVIEW_CLONE='' run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "${default}"
    git clone -q "${BARE}" "${REVIEW_CLONE}"
    git -C "${REVIEW_CLONE}" branch -q --track stale origin/main
    git -C "${REVIEW_CLONE}" config branch.stale.merge refs/heads/nope
    run flow cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    git -C "${REVIEW_CLONE}" rev-parse -q --verify refs/heads/stale
    assert_output_contains "not a clone of"
}

@test "cleanup-merged: refuses to run outside the container" {
    cleanup_setup
    work task/t-1-one
    AGENTIC_WORK_CONTAINER='' run flow cleanup-merged
    [ "${status}" -eq 1 ]
    assert_output_contains "inside the devcontainer"
    assert_kept task/t-1-one
    [ ! -s "${STUB_GH_LOG}" ]
}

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
    run just pick
    [ "${status}" -eq 3 ] || fail "${output}"
    run --separate-stderr just pick --offline # t-1 still has the worktree from above
    assert_idle "no eligible task"
    git worktree remove --force "${WT}"
    git branch -q -D "${BRANCH}"
    run --separate-stderr just pick --offline
    assert_pick t-1
}

@test "just cleanup-merged: works through the recipe and still recognises the caller's own worktree" {
    command -v just >/dev/null || skip "just not installed"
    mkdir -p scripts
    cp "${REPO_ROOT}/justfile" .
    cp "${REPO_ROOT}"/scripts/agent-*.sh scripts/
    cleanup_setup
    work task/t-1-one
    github task/t-1-one MERGED:task/t-1-one
    github_api
    cd .worktrees/t-1-one
    run just --justfile "${R}/justfile" --working-directory "${R}" cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_kept task/t-1-one
    assert_line kept task/t-1-one "current directory"
    cd "${R}"
    run just cleanup-merged
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_gone task/t-1-one
}

@test "usage: unknown commands and missing arguments fail" {
    for args in "" "nope" "start-task" "start-task --offline" "start-task t-1 main extra" "sync-main extra" "pick extra" "pick --offline extra" "cleanup-merged extra"; do
        # shellcheck disable=SC2086 # split on purpose
        run flow ${args}
        [ "${status}" -eq 1 ] || fail "'${args}': ${output}"
        assert_output_contains "usage"
    done
}
