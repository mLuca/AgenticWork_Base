#!/usr/bin/env bats
# scripts/captain.sh: where it runs, what it shares with the other scripts, and bash 3.2 (spec 0004 §4.5, §4.6; ADR-0015)
# The commands have files of their own: captain-*.bats.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
}

# --- where it runs ---------------------------------------------------------------

@test "refuses every command in the container, before anything else" {
    export AGENTIC_WORK_CONTAINER=1
    for args in "register --workspace /w" "start x --workspace /w" "stop --key x" status --help "exec pick" "herdr pane list"; do
        # shellcheck disable=SC2086 # several arguments
        refused "container" captain ${args}
    done
    assert_no_docker
    assert_no_gh
    assert_no_record
}

@test "usage shows how to create the clone, from anywhere" {
    run bash "${SEED}/scripts/captain.sh" --help
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "git clone https://github.com/<owner>/<repo> ~/.agenticwork/<owner>/<repo>/main"
    assert_output_contains "register --workspace <path>"
    refused "Usage" captain
    refused "Usage" captain frobnicate
}

@test "refuses outside its own clone, without running git there" {
    git -C "${SEED}" remote add origin https://github.com/acme/widgets
    # A checkout that the container can write to could name a program here, which git would run.
    git -C "${SEED}" config core.fsmonitor "touch ${BATS_TEST_TMPDIR}/pwned; false"
    for args in "start x --workspace /w" "stop --key x" status "exec --workspace /w pick" "herdr --workspace /w pane list"; do
        # shellcheck disable=SC2086 # several arguments
        refused "runs only from" bash "${SEED}/scripts/captain.sh" ${args}
        assert_output_contains "git clone https://github.com/"
    done
    [ ! -e "${BATS_TEST_TMPDIR}/pwned" ] || fail "git ran in the shared checkout"
    # Not the clone itself, but a worktree of it
    git -C "${CLONE}" worktree add -q "${RUNS}/plan" -b plan/x
    refused "not a clone of its own" bash "${RUNS}/plan/scripts/captain.sh" status
    assert_no_gh
}

@test "refuses a link to the shared checkout, and a worktree of it, in the clone's place" {
    rm -rf "${CLONE}"
    git -C "${SEED}" remote add origin https://github.com/acme/widgets
    ln -s "${SEED}" "${CLONE}"
    refused "runs only from" captain status
    rm "${CLONE}"
    git -C "${SEED}" checkout -q -b other
    git -C "${SEED}" worktree add -q "${CLONE}" main
    refused "not a clone of its own" captain status
    # A link further up leads to a real clone, but not to one in this place.
    git -C "${SEED}" worktree remove "${CLONE}"
    clone_at "${CLONE}"
    mkdir "${BATS_TEST_TMPDIR}/elsewhere"
    mv "${HOME}/.agenticwork/acme" "${BATS_TEST_TMPDIR}/elsewhere/acme"
    ln -s "${BATS_TEST_TMPDIR}/elsewhere/acme" "${HOME}/.agenticwork/acme"
    refused "is a link" captain status
}

@test "accepts another spelling of HOME, and any current directory" {
    ln -s "${HOME}" "${BATS_TEST_TMPDIR}/home-link"
    for home in "${BATS_TEST_TMPDIR}/home-link" "${HOME}/" "${HOME}/../home"; do
        HOME="${home}" run captain status
        [ "${status}" -eq 0 ] || fail "HOME=${home}:" "${output}"
    done
    run bash "${BATS_TEST_TMPDIR}/home-link/.agenticwork/acme/widgets/main/scripts/captain.sh" status
    [ "${status}" -eq 0 ] || fail "${output}"
    cd "${CLONE}/scripts"
    run bash captain.sh status
    [ "${status}" -eq 0 ] || fail "${output}"
    HOME="" refused "HOME" captain status
}

@test "the caller's Git variables don't lead it to another repository" {
    GIT_DIR="${SEED}/.git" GIT_WORK_TREE="${SEED}" run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    git -C "${CLONE}" checkout -q -b other
    GIT_DIR="${SEED}/.git" GIT_WORK_TREE="${SEED}" refused "branch" captain status
}

@test "refuses another branch, a detached HEAD and local changes" {
    git -C "${CLONE}" checkout -q -b other
    refused "not on the branch main" start
    git -C "${CLONE}" checkout -q --detach main
    refused "not on the branch main" captain status
    git -C "${CLONE}" checkout -q main
    git -C "${CLONE}" config status.showUntrackedFiles no
    touch "${CLONE}/new"
    refused "local changes" start
    rm "${CLONE}/new"
    echo '# changed' >> "${CLONE}/scripts/captain.sh"
    refused "local changes" captain status
    git -C "${CLONE}" add -A
    refused "local changes" captain stop --key x
    assert_no_gh
    assert_no_record
}

@test "refuses commits on main that GitHub doesn't have" {
    echo '# mine' >> "${CLONE}/scripts/captain.sh"
    (cd "${CLONE}" && commit_all "local commit")
    refused "commits that GitHub's main doesn't have" captain status
    refused "commits that GitHub's main doesn't have" start
    # Also if a moved remote-tracking branch hides them until the fetch
    git -C "${CLONE}" update-ref refs/remotes/origin/main HEAD
    refused "commits that GitHub's main doesn't have" start
    assert_no_gh
    assert_no_record
}

@test "refuses an origin other than the repository of its path" {
    for url in https://github.com/acme/other https://github.com/acme https://gitlab.com/acme/widgets \
        git@github.com:acme/widgets.git https://github.com.evil.example/acme/widgets /srv/acme/widgets; do
        git -C "${CLONE}" remote set-url origin "${url}"
        refused "origin" captain status
    done
    git -C "${CLONE}" remote set-url origin https://someone:tok-secret@github.com/acme/widgets
    refused "origin" captain status
    assert_output_lacks "tok-secret"
    git -C "${CLONE}" remote remove origin
    refused "origin" captain status
}

@test "accepts the usual spellings of the origin" {
    for url in https://github.com/acme/widgets.git https://github.com/acme/widgets/ https://github.com/Acme/Widgets; do
        git -C "${CLONE}" remote set-url origin "${url}"
        run captain status
        [ "${status}" -eq 0 ] || fail "${url}:" "${output}"
    done
}

# --- shared with the other scripts ---------------------------------------------------

@test "every protected file is a gate change in captain.sh" {
    # check-pr refuses such a PR before it lists gate changes, so this runs the functions themselves.
    sed -n '/^NEWLINE=/p; /^\(PROTECTED_PATHS\|GATE_PATHS\|AGENT_FILES\)="/,/"$/p
        /^\(matching_files\|require_unprotected\|find_gate_changes\)() {$/,/^}$/p' "${REPO_ROOT}/scripts/captain.sh" > "${BATS_TEST_TMPDIR}/functions"
    # shellcheck source=/dev/null
    . "${BATS_TEST_TMPDIR}/functions"
    upper() { tr '[:lower:]' '[:upper:]' <<<"$1"; }
    refuse() { REFUSED="$2"; }
    project_gate_paths() { :; }
    indented() { sed 's/^/  /'; }
    die() { fail "$*"; }
    # The files come from the lists themselves, so a new entry is covered at once.
    CHANGED="$(while IFS= read -r entry; do printf '%s\n' "${entry}/x" "$(upper "${entry}")"; done <<<"${PROTECTED_PATHS}"
        while IFS= read -r entry; do printf '%s\n' "${entry}/x" "sub/${entry}" "sub/dir/$(upper "${entry}")/y"; done <<<"${AGENT_FILES}")"
    [ "$(wc -l <<<"${CHANGED}")" -gt 50 ] || fail "${CHANGED}"
    require_unprotected
    [ "$(grep '^  ' <<<"${REFUSED}")" = "$(indented <<<"${CHANGED}")" ] || fail "not all are protected:" "${REFUSED}"
    find_gate_changes
    diff <(cat <<<"${CHANGED}") <(cat <<<"${PR_GATES}") || fail "protected files that are no gate change"
}

@test "the lists and the frontmatter parser are those of the other scripts" {
    for script in captain agent-pr; do
        for part in '^GATE_PATHS="/,/"$' '^AGENT_FILES="/,/"$' '^matching_files() {$/,/^}$'; do
            sed -n "/${part}/p" "${REPO_ROOT}/scripts/${script}.sh" > "${BATS_TEST_TMPDIR}/part"
            [ -s "${BATS_TEST_TMPDIR}/part" ] || fail "${script}.sh has nothing like ${part}"
            cat "${BATS_TEST_TMPDIR}/part"
        done > "${BATS_TEST_TMPDIR}/${script}"
    done
    diff "${BATS_TEST_TMPDIR}/captain" "${BATS_TEST_TMPDIR}/agent-pr" || fail "captain.sh and agent-pr.sh differ"
    for script in captain task-workflow; do
        for name in frontmatter fm_scalar fm_tags has_tag; do
            sed -n "/^${name}() {\$/,/^}\$/p" "${REPO_ROOT}/scripts/${script}.sh"
        done > "${BATS_TEST_TMPDIR}/${script}"
        [ "$(grep -c '^}$' "${BATS_TEST_TMPDIR}/${script}")" -eq 4 ] || fail "a function is missing in ${script}.sh"
        sed -n "/^AWK_YAML='\$/,/^'\$/p" "${REPO_ROOT}/scripts/${script}.sh" > "${BATS_TEST_TMPDIR}/yaml"
        [ -s "${BATS_TEST_TMPDIR}/yaml" ] || fail "AWK_YAML is missing in ${script}.sh"
        cat "${BATS_TEST_TMPDIR}/yaml" >> "${BATS_TEST_TMPDIR}/${script}"
    done
    diff "${BATS_TEST_TMPDIR}/captain" "${BATS_TEST_TMPDIR}/task-workflow"
}

# --- bash 3.2 ------------------------------------------------------------------------

# newer_bash <file>: print the lines that bash 3.2, the bash of macOS, can't run or runs with another result: it keeps
# the quotes of a quoted replacement, and reads nothing from `. <(...)`. CI has only a newer one.
# This finds the usual constructs, not everything. A list of its own may be empty, which is an error there with
# `set -u`, so arrays aren't used at all.
#
# To run the captain*.bats files under the real bash 3.2, take a host with Docker; the dev container has none. In the
# root folder of a checkout, in bash (on Windows in Git Bash), this line runs them as they are in the last commit:
#
# git archive HEAD | MSYS_NO_PATHCONV=1 docker run --rm -i bash:3.2 sh -c 'mkdir repo && cd repo && tar -xf - && apk add --no-cache bats coreutils diffutils findutils gawk git grep jq sed && bash --version && bats tests/captain*.bats'
#
# It names the version of bash, then the tests, and its exit code is 0 if all of them pass. The image is Alpine with
# bash 3.2 first in PATH. The packages are bats, git, jq and the GNU tools, so this doesn't show how macOS's tools behave.
newer_bash() {
    # In the last pattern: ${name/, what is replaced (quoted or not), a slash, and a quote before the closing brace.
    grep -nE \
        -e '(^|[^[:alnum:]_])(mapfile|readarray|coproc)([^[:alnum:]_]|$)' \
        -e '(declare|local|typeset|readonly)[[:space:]]+-[[:alpha:]]*[aAnglu]' \
        -e '\$\{[!#]?[[:alnum:]_]+\[[@*]\]' \
        -e '[[:alnum:]_]=\(([^(]|$)' \
        -e '\$\{[[:alnum:]_@*]+(,|\^|@[[:alpha:]]\})' \
        -e '&>>|\|&|;;&|;&' \
        -e '%\([^)]*\)T' \
        -e '(\[\[|\[|test)[[:space:]]+(-v|-R)[[:space:]]' \
        -e 'wait[[:space:]]+-n|shopt|BASHPID|EPOCH(SECONDS|REALTIME)|\{[[:alnum:]_]+\}[<>]' \
        -e '(^|[[:space:];&|(!])(\.|source)[[:space:]]+<\(' \
        -e '\$\{[[:alnum:]_]+//?("([^"\]|\\.)*"|'\''[^'\'']*'\''|\\.|\$\{[^}]*\}|[^]["'\''\/}]|\[(\[:[a-z]+:\]|[^]])+\])+/([^}"'\''\]|\\.|\$\{[^}]*\})*["'\'']' "$1"
}

@test "captain.sh has none of the constructs that bash 3.2 lacks" {
    while IFS= read -r line; do
        newer_bash <(printf '%s\n' "${line}") >/dev/null || fail "newer_bash misses: ${line}"
    done <<'LINES'
mapfile -t files < list
declare -A seen
local -n ref="$1"
echo "${args[@]}"
args=("$@")
args=()
echo "${name,,}" "${name^}"
echo "${name@Q}"
make &>> log
make |& tee log
printf '%(%s)T\n' -1
[[ -v name ]]
wait -n
echo "${text//old/"${new}"}"
echo "${text/#old/"new"}"
echo "${text//"${old}"/"${new}"}"
echo "${text//'old'/'new'}"
out="${out//'{{println "end"}}'/"end"$'\n'}"
. <(echo 'name=x')
if source <(echo 'name=x'); then echo; fi
LINES
    # These are fine in bash 3.2.
    while IFS= read -r line; do
        ! newer_bash <(printf '%s\n' "${line}") >/dev/null || fail "newer_bash finds: ${line}"
    done <<'LINES'
echo "${text//old/${new}}" "${text//"${old}"/ }"
echo "${text//$'\n'/ }" "${file/\//-}" "${name#"${prefix}/"}"
echo "${name:-"a/b"}" "${url%/*}/"
. "${HUB}/hook"
diff <(echo a) <(echo b)
LINES
    run newer_bash "${REPO_ROOT}/scripts/captain.sh"
    [ "${status}" -eq 1 ] || fail "${output}"
}

@test "the fake docker prints a label, a name and mounts with an & unchanged" {
    container c1 '/e/R&D "x"/widgets' running '/e/R&D/a\&b' '/workspaces/R&D'
    echo 'name&of&c1' > "${HUB}/docker/c1/name"
    export MSYS_NO_PATHCONV=1
    run docker container inspect --format '{{index .Config.Labels "devcontainer.local_folder"}}|{{println .Name}}{{println .State.Status}}{{range .Mounts}}{{println .Type}}{{println .Source}}{{println .Destination}}{{end}}' c1 < /dev/null
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "${output%%$'\n'volume*}" = $'/e/R&D "x"/widgets|/name&of&c1\nrunning' ] || fail "${output}"
    assert_output_contains $'\nbind\n/e/R&D/a\\&b\n/workspaces/R&D\n'
    run docker container inspect --format '{{println "container" .Name}}{{range .Mounts}}{{println "type" .Type}}{{println "source" .Source}}{{println "volume" .Name}}{{end}}{{println "end"}}' c1 < /dev/null
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "${output%%$'\n'type*}" = 'container /name&of&c1' ] || fail "${output}"
    assert_output_contains $'\ntype bind\nsource /e/R&D/a\\&b\nvolume \n'
}
