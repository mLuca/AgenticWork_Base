# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2154 # literal $ and backticks; variables for the test files; $status, $output and $stderr are bats'
# shellcheck disable=SC2119,SC2120 # only the test files call started with options
# Shared setup and helpers of the captain*.bats files, which test scripts/captain.sh. In setup():
#
#     load test_helper
#     load captain-helper
#     captain_setup
#
# GitHub is a local bare repository plus a fake `gh` that applies the script's real --jq filters.
# Docker is a fake that fills in the script's real --format templates.

captain_setup() {
    command -v jq >/dev/null || skip "jq not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GH_REPO GH_HOST AGENTIC_WORK_CONTAINER CDPATH

    HUB="${BATS_TEST_TMPDIR}/hub"
    CALLS="${HUB}/calls.log"
    REAL_JQ="$(command -v jq)"
    REAL_DATE="$(command -v date)"
    export HUB CALLS REAL_JQ REAL_DATE
    mkdir -p "${HUB}"
    : > "${CALLS}"
    echo '{"viewerPermission":"ADMIN"}' > "${HUB}/repo.json"
    echo '[]' > "${HUB}/prs.json"
    "${REAL_JQ}" -s 'map(.rules) | add' "${REPO_ROOT}/.github/rulesets/main.json" "${REPO_ROOT}/.github/rulesets/approval-main.json" > "${HUB}/rules.json"
    fake_gh
    fake_docker
    host_tools

    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    # The clone has GitHub's URL, and this rule of the user's configuration leads it to the local repository.
    export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/gitconfig"
    git config --file "${GIT_CONFIG_GLOBAL}" "url.${HUB}/widgets.git.insteadOf" https://github.com/acme/widgets

    SEED="${BATS_TEST_TMPDIR}/seed"
    git_init "${SEED}"
    mkdir "${SEED}/scripts"
    cp "${REPO_ROOT}/scripts/captain.sh" "${SEED}/scripts/"
    config true approval
    (cd "${SEED}" && commit_all "first")
    git clone -q --bare "${SEED}" "${HUB}/widgets.git"

    RUNS="${HOME}/.agenticwork/acme/widgets"
    CLONE="${RUNS}/main"
    RECORD="${RUNS}/captain-run"
    NOTE="${RUNS}/captain-clone"
    # It is a local folder after all, where git would make hard links instead of copies.
    git clone -q --no-hardlinks https://github.com/acme/widgets "${CLONE}"
    cd "${BATS_TEST_TMPDIR}" || return 1
    # Every command but the help needs the noted clone.
    captain register --workspace /e/dev/widgets 2>/dev/null || fail "register failed"
    rm "${HUB}/docker-calls"
}

# gh 2.108.0 writes such a hint to stderr when a coding agent calls it, also if the call succeeds. This one does it
# before and after everything else in every call, so no answer and no reason may be read together with it.
fake_gh() {
    cat > "${HUB}/hint" <<'HINT'
hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:
    gh event listen --resource https://github.com/acme/widgets/pull/5 --event com.github.pull_request.review.submitted.v1
  - It prints the first event as a JSON line on stdout and exits; run it again to wait for the next one.
	- See `gh event listen --help` for other event types.
HINT
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
all="$*"
echo "${all//$'\n'/ }" >> "${CALLS}"
cat "${HUB}/hint" >&2
trap 'cat "${HUB}/hint" >&2' EXIT
[ ! -e "${HUB}/gh-fails" ] || { cat "${HUB}/gh-fails" >&2; exit 1; }
# A test can put a script in the place of a hook: something that happens just then.
hook() { [ ! -e "${HUB}/on-$1" ] || . "${HUB}/on-$1"; }
args=("$@") filter=. pages=first
while [ "$#" -gt 0 ]; do
    case "$1" in --jq) filter="$2" ;; --paginate) pages=all ;; esac
    shift
done
case "${all}" in
    "api --method POST repos/acme/widgets/pulls/5/reviews "* | "api --method PUT repos/acme/widgets/pulls/5/reviews/"* | "pr merge "*)
        bash "${HUB}/write.sh" "${args[@]}"
        exit
        ;;
    "api --paginate repos/acme/widgets/pulls/5/reviews?per_page=100 "*) hook reviews; file=reviews.json ;;
    "pr view 5 -R acme/widgets --json state,headRefOid "*) hook state; file=pr.json ;;
    "repo view acme/widgets --json mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed "*) file=repo.json ;;
    "pr view 5 -R acme/widgets --json "*) file=pr.json ;;
    "api user --jq "*) file=user.json ;;
    "api --paginate repos/acme/widgets/commits/"*"/check-runs?per_page=100 "* | "api --paginate repos/acme/widgets/commits/"*"/status?per_page=100 "*)
        file="${all#*/commits/}"
        file="${file%%\?*}"
        file="${file/\//-}.json" # <commit>-check-runs.json, <commit>-status.json
        ;;
    "repo view acme/widgets --json viewerPermission "*) hook role; file=repo.json ;;
    "api --paginate repos/acme/widgets/rules/branches/main"*) file=rules.json ;;
    "pr list -R acme/widgets --state open "*) file=prs.json ;;
    *) echo "fake gh: no route for ${all}" >&2; exit 99 ;;
esac
# A file can hold several documents: the pages of the answer. The filter runs on each, as in the real gh.
if [ "${pages}" = all ]; then "${REAL_JQ}" -rc "${filter}" "${HUB}/${file}"; else "${REAL_JQ}" -nrc "input | ${filter}" "${HUB}/${file}"; fi
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
}

# The containers are folders in $HUB/docker: see container. `docker exec` keeps its arguments in $HUB/exec-args, each
# ended by a NUL, and what it could read from stdin in $HUB/exec-stdin. It answers with exec-out, exec-err and exec-status.
# The options of a volume are lines "<key> <value>" in $HUB/volumes/<name>.
fake_docker() {
    mkdir "${HUB}/docker" "${HUB}/volumes"
    cat > "${STUB_GH_DIR}/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
all="$*"
echo "${all//$'\n'/ }" >> "${HUB}/docker-calls"
[ "${MSYS_NO_PATHCONV:-}" = 1 ] || { echo "fake docker: Git Bash would rewrite paths in: ${all}" >&2; exit 99; }
[ ! -e "${HUB}/docker-fails" ] || { cat "${HUB}/docker-fails" >&2; exit 1; }
# fill <old> <new>: replace <old> in $out. ${out//old/"${new}"} would keep the quotes in bash 3.2, and without them
# bash 5.2 and later put <old> in the place of each & in the new text.
fill() {
    local rest="${out}"
    out=""
    while [ "${rest#*"$1"}" != "${rest}" ]; do
        out+="${rest%%"$1"*}$2"
        rest="${rest#*"$1"}"
    done
    out+="${rest}"
}
cat > "${HUB}/stdin" # like a program that takes all it can get
case "${all}" in
    "ps --all --quiet --no-trunc")
        for c in "${HUB}/docker"/*; do [ ! -d "${c}" ] || echo "${c##*/}"; done
        ;;
    "container inspect --format {{println \"container\" "*)
        format="$4"
        shift 4
        block='{{range .Mounts}}{{println "type" .Type}}{{println "source" .Source}}{{println "volume" .Name}}{{end}}'
        for id; do
            c="${HUB}/docker/${id}" mounts=""
            [ -d "${c}" ] || { echo "Error response from daemon: No such container: ${id}" >&2; exit 1; }
            while IFS=$'\t' read -r type source _; do
                volume=""
                if [ "${type}" = volume ]; then volume="${source%/_data}"; volume="${volume##*/}"; fi
                mounts+="type ${type}"$'\n'"source ${source}"$'\n'"volume ${volume}"$'\n'
            done < "${c}/mounts"
            out="${format}"
            fill "${block}" "${mounts}"
            fill '{{println "container" .Name}}' "container /$(cat "${c}/name")"$'\n'
            fill '{{println "end"}}' $'end\n'
            case "${out}" in *'{{'*) echo "fake docker: unknown template: ${out}" >&2; exit 99 ;; esac
            printf '%s\n' "${out}"
        done
        ;;
    "volume inspect --format "*)
        [ "$4" = '{{range $key, $value := .Options}}{{println "option" $key $value}}{{end}}{{println "end"}}' ] \
            || { echo "fake docker: unknown template: $4" >&2; exit 99; }
        shift 4
        for name; do
            [ ! -e "${HUB}/volumes/${name}" ] || sed 's/^/option /' "${HUB}/volumes/${name}"
            printf 'end\n\n'
        done
        ;;
    "ps --all --quiet --no-trunc --filter label=devcontainer.local_folder")
        for c in "${HUB}/docker"/*; do [ ! -e "${c}/label" ] || echo "${c##*/}"; done
        ;;
    "container inspect --format "*)
        [ "$#" -eq 5 ] || { echo "fake docker: one container at a time: ${all}" >&2; exit 99; }
        c="${HUB}/docker/$5" out="$4" mounts=""
        [ -d "${c}" ] || { echo "Error response from daemon: No such container: $5" >&2; exit 1; }
        while IFS=$'\t' read -r type source destination; do
            mounts+="${type}"$'\n'"${source}"$'\n'"${destination}"$'\n'
        done < "${c}/mounts"
        fill '{{range .Mounts}}{{println .Type}}{{println .Source}}{{println .Destination}}{{end}}' "${mounts}"
        fill '{{println .State.Status}}' "$(cat "${c}/status")"$'\n'
        fill '{{println .Name}}' "/$(cat "${c}/name")"$'\n'
        label="$(cat "${c}/label"; echo .)" # keeps line breaks at the end, as docker does
        fill '{{index .Config.Labels "devcontainer.local_folder"}}' "${label%.}"
        case "${out}" in *'{{'*) echo "fake docker: unknown template: ${out}" >&2; exit 99 ;; esac
        printf '%s\n' "${out}"
        ;;
    "exec "*)
        printf '%s\0' "$@" > "${HUB}/exec-args"
        mv "${HUB}/stdin" "${HUB}/exec-stdin"
        cat "${HUB}/exec-out" 2>/dev/null || true
        cat "${HUB}/exec-err" >&2 2>/dev/null || true
        exit "$(cat "${HUB}/exec-status" 2>/dev/null || echo 0)"
        ;;
    *) echo "fake docker: no answer for ${all}" >&2; exit 99 ;;
esac
STUB
    chmod +x "${STUB_GH_DIR}/bin/docker"
}

# docker_first <shell code>: the fake docker does this before it answers. The code can use $all, its arguments.
docker_first() {
    local docker="${STUB_GH_DIR}/bin/docker" fine="${HUB}/fine-docker"
    [ -e "${fine}" ] || cp "${docker}" "${fine}"
    { head -n 4 "${fine}"; echo "$1"; tail -n +5 "${fine}"; } > "${docker}"
}

# less_patience: the clone's captain.sh waits only a second for docker, so that no test has to wait for long
less_patience() {
    sed -i 's/^DOCKER_SECONDS=.*/DOCKER_SECONDS=1/' "${SEED}/scripts/captain.sh"
    ! git -C "${SEED}" diff --quiet || fail "DOCKER_SECONDS is not there"
    push_main "less patience"
    git -C "${CLONE}" pull -q
}

# container <id> <label> [<status> [<bind mount's source> [<destination>]]]: a dev container with the mounts of a
# real one. A volume sits above the project's folder, and comes first.
container() {
    local dir="${HUB}/docker/$1"
    mkdir -p "${dir}"
    printf '%s' "$2" > "${dir}/label"
    echo "${3:-running}" > "${dir}/status"
    echo "name-of-$1" > "${dir}/name"
    printf '%s\t%s\t%s\n' \
        volume /var/lib/docker/volumes/vscode/_data /vscode \
        volume /var/lib/docker/volumes/workspaces/_data /workspaces \
        bind '\\wsl.localhost\Ubuntu\mnt\wslg\runtime-dir\wayland-0' /tmp/vscode-wayland.sock \
        bind "${4:-$2}" "${5:-/workspaces/widgets}" \
        volume /var/lib/docker/volumes/claude/_data /home/dev/.claude > "${dir}/mounts"
}

# The host may be macOS or Git Bash: no jq, no just, and nothing that only the GNU tools understand.
# `date` answers only +%s; a time in $HUB/now replaces the real one.
host_tools() {
    local tool
    # macOS has readlink, too, but not all the options of GNU's.
    printf '#!/bin/sh\ncase "$1" in -*) echo "readlink called with: $*" >&2; exit 97 ;; esac\nexec "%s" "$@"\n' "$(command -v readlink)" \
        > "${STUB_GH_DIR}/bin/readlink"
    chmod +x "${STUB_GH_DIR}/bin/readlink"
    for tool in jq just stat realpath sha256sum tac; do
        printf '#!/bin/sh\necho "%s called" >&2\nexit 97\n' "${tool}" > "${STUB_GH_DIR}/bin/${tool}"
        chmod +x "${STUB_GH_DIR}/bin/${tool}"
    done
    cat > "${STUB_GH_DIR}/bin/date" <<'STUB'
#!/bin/sh
[ "$*" = +%s ] || { echo "date called with: $*" >&2; exit 97; }
cat "${HUB}/now" 2>/dev/null || exec "${REAL_DATE}" +%s
STUB
    chmod +x "${STUB_GH_DIR}/bin/date"
}

# config <allowed> <gate> [<gate path>...]: .agenticwork.json of the seed
config() {
    local allowed="$1" gate="$2"
    shift 2
    "${REAL_JQ}" -n --argjson a "${allowed}" --arg g "${gate}" \
        '{version: 1, pr: {gate_paths: $ARGS.positional}, github: {tier: 2, merge_gate: $g}, captain: {allowed: $a}}' \
        --args "$@" > "${SEED}/.agenticwork.json"
}

# push_main <message>: commit the seed and push it to GitHub's main
push_main() { (cd "${SEED}" && commit_all "$1" && git push -q "${HUB}/widgets.git" main); }

captain() { bash "${CLONE}/scripts/captain.sh" "$@"; }
start() { captain start "spec 0002 Phase 2" --workspace /e/dev/widgets "$@"; }
# clone_at <folder>: another clone of the project; in <folder>/scripts/captain.sh is its script
clone_at() { git clone -q --no-hardlinks https://github.com/acme/widgets "$1"; }
# started [<option>...]: start a run and set KEY. That start asked docker about the place doesn't count afterwards.
started() {
    KEY="$(start "$@" 2>/dev/null)" || fail "start failed"
    rm -f "${HUB}/docker-calls"
}
now_is() { echo "$1" > "${HUB}/now"; }

# refused <text> <command>...: the command exits 1 and says why
refused() {
    local text="$1"
    shift
    run "$@"
    [ "${status}" -eq 1 ] || fail "expected exit 1, got ${status}: $*" "${output}"
    assert_output_contains "${text}"
    assert_output_lacks "hint:"
    assert_output_lacks "gh event listen"
}
assert_no_record() { [ ! -e "${RECORD}" ] || fail "there is a record:" "$(cat "${RECORD}")"; }
assert_no_gh() { [ ! -s "${CALLS}" ] || fail "gh was called:" "$(cat "${CALLS}")"; }
assert_active() {
    run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Mode: Captain"
}
assert_buddy() {
    run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Mode: Buddy"
}

assert_no_docker() { [ ! -e "${HUB}/docker-calls" ] || fail "docker was called:" "$(cat "${HUB}/docker-calls")"; }
# assert_exec <argument>...: `docker exec` got exactly these arguments
assert_exec() {
    printf '%s\0' exec "$@" > "${HUB}/expected"
    cmp "${HUB}/expected" "${HUB}/exec-args" || fail "docker exec got:" "$(tr '\0' '\n' < "${HUB}/exec-args")"
    rm "${HUB}/exec-args"
}

# --- pull requests, for check-pr and merge ---------------------------------------------

# task <file> <id> <status> [<tag>...]: a task file of the seed
task() {
    local path="${SEED}/tasks/$1" id="$2" status="$3"
    shift 3
    mkdir -p "$(dirname "${path}")"
    printf -- '---\nid: "%s"\ntitle: "Task"\nstatus: %s\ntags: [%s]\n---\n\n# Task\n' "${id}" "${status}" "$(IFS=,; echo "$*")" > "${path}"
}

# project [<gate path>...]: a main with tasks, and a run in progress. t-1-b has a longer id than t-1, h-1 is for a human.
project() {
    config true approval "$@"
    task t-1.md t-1 pending x
    task t-1-b.md t-1-b pending x
    task sub/h-1.md h-1 pending human x
    task done.md t-9 completed approved
    mkdir -p "${SEED}/src"
    echo one > "${SEED}/src/a.txt"
    push_main "project"
    echo '{"login":"human"}' > "${HUB}/user.json"
    echo '{"viewerPermission":"ADMIN","mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":true}' > "${HUB}/repo.json"
    green_on "$(in_seed rev-parse main)"
    started
}

in_seed() { git -C "${SEED}" "$@"; }
branch() { in_seed checkout -q -f -B "$1" main; }

FIRST="Workflow & Tooling Checks"
SECOND="Completed tasks carry the approved tag"
# run_of <name> [<state> [<started> [<app id> [<id>]]]]: a check run as GitHub's API shows it. A dash as the start means none.
run_of() {
    "${REAL_JQ}" -nc --arg name "$1" --arg state "${2:-success}" --arg started "${3:-2026-01-01T10:00:00Z}" --argjson app "${4:-15368}" --argjson id "${5:-1}" '
        ($state | IN("queued", "in_progress")) as $open
        | {id: $id, name: $name, app: {id: $app}, status: (if $open then $state else "completed" end),
           conclusion: (if $open then null else $state end), started_at: (if $started == "-" then null else $started end)}'
}
# runs_on <commit>: the check runs from stdin become the answer for this commit, on one page. No commit statuses.
runs_on() {
    "${REAL_JQ}" -sc '{total_count: length, check_runs: .}' > "${HUB}/$1-check-runs.json"
    echo '{"statuses":[]}' > "${HUB}/$1-status.json"
}
all_green() { run_of "${FIRST}"; run_of "${SECOND}"; }
green_on() { all_green | runs_on "$1"; }

# open_pr: commit everything on the seed's branch and open it as PR 5 by the agents' account, with green checks. Sets SHA.
open_pr() {
    (cd "${SEED}" && git add -A && git commit -q --allow-empty -m "work")
    SHA="$(in_seed rev-parse HEAD)"
    in_seed push -q -f "${HUB}/widgets.git" HEAD:refs/pull/5/head
    "${REAL_JQ}" -n --arg sha "${SHA}" --arg branch "$(in_seed symbolic-ref --short HEAD)" \
        '{state: "OPEN", isDraft: false, baseRefName: "main", isCrossRepository: false, headRefOid: $sha, mergeable: "MERGEABLE",
          author: {login: "agents"}, headRefName: $branch}' > "${HUB}/pr.json"
    green_on "${SHA}"
}
# pr_is <jq filter>: change what GitHub says about the PR
pr_is() {
    "${REAL_JQ}" "$1" "${HUB}/pr.json" > "${HUB}/pr.new"
    mv "${HUB}/pr.new" "${HUB}/pr.json"
}
# task_pr: a branch that completes t-1, approved
task_pr() {
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    echo two > "${SEED}/src/a.txt"
    open_pr
}

check_pr() { captain check-pr 5 "${SHA}" --key "${KEY}" "$@"; }
assert_only_reads() {
    local writes
    writes="$(grep -vE '^(repo view|pr view|pr list|api user|api --paginate) ' "${CALLS}" || true)"
    writes+="$(grep -E ' (-X|--method|-f|-F|--field|--raw-field|--input)([ =]|$)' "${CALLS}" || true)"
    [ -z "${writes}" ] || fail "gh was asked for more than reading:" "${writes}"
}
mergeable() {
    run --separate-stderr check_pr "$@"
    [ "${status}" -eq 0 ] || fail "expected exit 0, got ${status}" "${stderr}"
    assert_only_reads
}
# not_mergeable <condition> <text> [<option>...]: exit 2 with the condition and the reason, and nothing on stdout
not_mergeable() {
    local condition="$1" text="$2"
    shift 2
    run --separate-stderr check_pr "$@"
    [ "${status}" -eq 2 ] || fail "expected exit 2 for ${condition}, got ${status}" "${output}" "${stderr}"
    [ -z "${output}" ] || fail "stdout:" "${output}"
    output="${stderr}"
    assert_output_contains "ERROR: captain.sh: PR #5 may not be merged (${condition}): "
    assert_output_contains "${text}"
    assert_only_reads
}
# unreadable <text> [<option>...]: exit 1
unreadable() {
    local text="$1"
    shift
    refused "${text}" check_pr "$@"
    assert_output_lacks "may be merged"
    assert_only_reads
}
