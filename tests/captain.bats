#!/usr/bin/env bats
# scripts/captain.sh: register, the start, stop and status of a Captain run, exec and herdr, check-pr and merge
# (spec 0004 §4.2, §4.5, §4.6, §5; ADR-0015). GitHub is a local bare repository plus a fake `gh` that applies the script's real --jq filters.
# Docker is a fake that fills in the script's real --format templates.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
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
            out="${format//"${block}"/"${mounts}"}"
            out="${out//'{{println "container" .Name}}'/"container /$(cat "${c}/name")"$'\n'}"
            out="${out//'{{println "end"}}'/"end"$'\n'}"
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
        out="${out//'{{range .Mounts}}{{println .Type}}{{println .Source}}{{println .Destination}}{{end}}'/"${mounts}"}"
        out="${out//'{{println .State.Status}}'/"$(cat "${c}/status")"$'\n'}"
        out="${out//'{{println .Name}}'/"/$(cat "${c}/name")"$'\n'}"
        label="$(cat "${c}/label"; echo .)" # keeps line breaks at the end, as docker does
        out="${out//'{{index .Config.Labels "devcontainer.local_folder"}}'/"${label%.}"}"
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

assert_no_exec() { [ ! -e "${HUB}/exec-args" ] || fail "docker exec was called:" "$(tr '\0' '\n' < "${HUB}/exec-args")"; }
assert_no_docker() { [ ! -e "${HUB}/docker-calls" ] || fail "docker was called:" "$(cat "${HUB}/docker-calls")"; }
# assert_exec <argument>...: `docker exec` got exactly these arguments
assert_exec() {
    printf '%s\0' exec "$@" > "${HUB}/expected"
    cmp "${HUB}/expected" "${HUB}/exec-args" || fail "docker exec got:" "$(tr '\0' '\n' < "${HUB}/exec-args")"
    rm "${HUB}/exec-args"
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

# --- register: the place of the clone ----------------------------------------------

# clone_at <folder>: another clone of the project; in <folder>/scripts/captain.sh is its script
clone_at() { git clone -q --no-hardlinks https://github.com/acme/widgets "$1"; }
register_from() { bash "$1/scripts/captain.sh" register --workspace "${2:-/e/dev/widgets}"; }
# watch_git: from now on, each call of git is logged. A checkout can name programs that even a harmless call starts.
watch_git() {
    local real
    real="$(command -v git)"
    printf '#!/bin/sh\necho "git $*" >> "%s/git-calls"\nexec "%s" "$@"\n' "${HUB}" "${real}" > "${STUB_GH_DIR}/bin/git"
    chmod +x "${STUB_GH_DIR}/bin/git"
}
assert_no_git() { [ ! -e "${HUB}/git-calls" ] || fail "git was called:" "$(cat "${HUB}/git-calls")"; }
state_files() { find "${RUNS}" -maxdepth 1 -name 'captain-*' -type f -exec tail -n +1 {} +; }
# not_registered <text> <folder> [<workspace>]: register from there is refused, before any git, and changes no file
not_registered() {
    local before
    before="$(state_files)"
    rm -f "${HUB}/git-calls"
    refused "$1" register_from "$2" "${3:-/e/dev/widgets}"
    assert_no_git
    [ "$(state_files)" = "${before}" ] || fail "a file changed:" "$(state_files)"
}
# mounts <type> <source> [<volume>]: the only container has just this mount
mounts() {
    container m1 "" "${state:-running}"
    printf '%s\t%s\t/x\n' "$1" "$2" > "${HUB}/docker/m1/mounts"
}

@test "a clone works in any allowed folder after register, and before that only the help and register do" {
    rm "${NOTE}" "${RUNS}/captain-workspace"
    place="${BATS_TEST_TMPDIR}/Größe, my \"clones\" [1]/Captain's *"
    clone_at "${place}"
    watch_git
    for args in "start x --workspace /w" "stop --key x" status "exec --workspace /w pick" "herdr --workspace /w pane list" \
        "check-pr 5 0123456789012345678901234567890123456789 --key x" \
        "merge 5 0123456789012345678901234567890123456789 --key x --review y"; do
        # shellcheck disable=SC2086 # several arguments
        refused "captain.sh register --workspace" bash "${place}/scripts/captain.sh" ${args}
        assert_output_contains "no clone is noted"
    done
    assert_no_git
    assert_no_docker
    run bash "${place}/scripts/captain.sh" --help
    [ "${status}" -eq 0 ] || fail "${output}"
    run register_from "${place}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "replaces"
    assert_no_gh
    [ "$(cat "${NOTE}")" = "${place}" ] || fail "$(cat "${NOTE}")"
    CLONE="${place}"
    assert_buddy
    assert_output_contains "Clone: ${place}"
    started
    assert_active
    captain stop --key "${KEY}"
    # exec needs neither --workspace nor a run.
    container c1 'e:\dev\widgets'
    captain exec pick
    assert_exec -w /workspaces/widgets c1 just pick
}

@test "register creates the state folder, in lower case and only for the user" {
    rm -rf "${HOME}/.agenticwork"
    clone_at "${BATS_TEST_TMPDIR}/c"
    git -C "${BATS_TEST_TMPDIR}/c" remote set-url origin https://github.com/ACME/Widgets.git
    umask 000
    register_from "${BATS_TEST_TMPDIR}/c"
    [ "$(cat "${NOTE}")" = "${BATS_TEST_TMPDIR}/c" ]
    [ -z "$(find "${HOME}/.agenticwork" -type d ! -perm 700)" ] || fail "$(ls -lR "${HOME}/.agenticwork")"
}

@test "two clones whose origins differ only in case share one state folder, and the last one registered runs" {
    second="${BATS_TEST_TMPDIR}/second"
    clone_at "${second}"
    git -C "${second}" remote set-url origin https://github.com/Acme/WIDGETS
    run register_from "${second}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "replaces ${CLONE}"
    [ -d "${CLONE}/.git" ]
    refused "${second}" captain status
    assert_output_contains "runs only from"
    run bash "${second}/scripts/captain.sh" status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Clone: ${second}"
    # Again from the same place: nothing is replaced.
    run register_from "${second}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "replaces"
}

@test "register needs a workspace path and nothing else" {
    for args in "" "--workspace" "--workspace dev/x" "--workspace /w x" "--workspace /w --key x"; do
        # shellcheck disable=SC2086 # several arguments
        refused "Usage" captain register ${args}
    done
    assert_no_docker
}

@test "register refuses during a run, also from the same clone, and works after it" {
    clone_at "${BATS_TEST_TMPDIR}/second"
    now_is 1000000000
    started --hours 1
    watch_git
    not_registered "run is active" "${BATS_TEST_TMPDIR}/second" /other
    not_registered "run is active" "${CLONE}" /other
    assert_output_lacks "${KEY}"
    now_is 1000003600
    register_from "${BATS_TEST_TMPDIR}/second"
}

@test "register refuses a clone that isn't exactly GitHub's main, and changes nothing" {
    second="${BATS_TEST_TMPDIR}/second"
    clone_at "${second}"
    # Here the place is allowed, so git may run.
    unchanged() {
        refused "$1" register_from "${second}" /other
        [ "$(cat "${NOTE}")" = "${CLONE}" ] && [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ] || fail "$1: a file changed"
    }
    touch "${second}/new"
    unchanged "local changes"
    rm "${second}/new"
    git -C "${second}" checkout -q -b other
    unchanged "not on the branch main"
    git -C "${second}" checkout -q main
    (cd "${second}" && git commit -q --allow-empty -m mine)
    unchanged "commits that GitHub's main doesn't have"
    git -C "${second}" reset -q --hard origin/main
    # Git itself sees another origin than the file has.
    git config --file "${BATS_TEST_TMPDIR}/more" remote.origin.url https://github.com/acme/other
    git -C "${second}" config include.path "${BATS_TEST_TMPDIR}/more"
    unchanged "origin"
    git -C "${second}" config --unset include.path
    git -C "${second}" worktree add -q "${BATS_TEST_TMPDIR}/tree" -b plan/x
    refused "not a clone of its own" register_from "${BATS_TEST_TMPDIR}/tree"
    assert_no_gh
}

@test "register refuses every origin but a plain https one on GitHub, and never prints it" {
    watch_git
    config="${CLONE}/.git/config"
    cp "${config}" good
    for url in git@github.com:acme/widgets.git ssh://git@github.com/acme/widgets https://someone:tok-secret@github.com/acme/widgets \
        https://tok-secret@github.com/acme/widgets https://github.com@tok-secret/acme/widgets http://github.com/acme/widgets \
        https://gitlab.com/acme/tok-secret https://github.com.evil.example/acme/widgets https://github.com/acme \
        https://github.com/acme/widgets/tok-secret https://github.com/../widgets https://github.com/acme/.. https://github.com/acme/. \
        https://github.com//widgets 'https://github.com/acme/wid gets' 'https://github.com/acme/$(touch pwned)' https://github.com/acme/größe \
        'https://github.com/acme/widgets?tok-secret' '"https://github.com/acme/widgets"tok-secret' /srv/acme/widgets ""; do
        printf '[remote "origin"]\n\turl = %s\n' "${url}" > "${config}"
        not_registered "origin of ${CLONE}" "${CLONE}"
        assert_output_lacks "tok-secret"
        refused "origin of ${CLONE}" captain status
        assert_output_lacks "tok-secret"
    done
    assert_no_git
    # Two URLs, none, one that belongs to another remote or is only in a comment, and one from another file
    for text in $'[remote "origin"]\n\turl = https://github.com/acme/widgets\n\turl = https://github.com/acme/widgets' '[core]' \
        $'[remote "up"]\n\turl = https://github.com/acme/widgets' $'[remote "origin"]\n#\turl = https://github.com/acme/widgets' \
        $'[remote "origin"]\n[core]\n\turl = https://github.com/acme/widgets' $'[include]\n\tpath = ../../good'; do
        printf '%s\n' "${text}" > "${config}"
        not_registered "origin of ${CLONE}" "${CLONE}"
    done
    rm "${config}"
    ln -s "${PWD}/good" "${config}"
    not_registered "origin of ${CLONE}" "${CLONE}"
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
    assert_no_gh
}

@test "the origin is found in each usual way to write the configuration" {
    config="${CLONE}/.git/config"
    cp "${config}" good
    for text in $'[remote "origin"]\r\n\turl = https://github.com/acme/widgets\r' '[remote "origin"] url=https://github.com/acme/widgets' \
        $'  [Remote   "origin"]  \n  URL   =   https://github.com/Acme/Widgets.git/   ' \
        $'[branch "a]b"]\n\tx = y\n[remote "origin"]\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n\turl = https://github.com/acme/widgets'; do
        { sed '/^\[remote/,$d' good; printf '%s' "${text}"; } > "${config}"
        run captain status
        [ "${status}" -eq 0 ] || fail "${text}" "${output}"
    done
}

@test "in a place that isn't allowed or noted, no command calls git or a program that the checkout names" {
    # The shared checkout: a container mounts it. The programs that git would start are all of its choice.
    project="${BATS_TEST_TMPDIR}/project"
    clone_at "${project}"
    container c1 "${project}"
    for name in core.fsmonitor core.sshCommand core.pager alias.status credential.helper filter.x.clean diff.external; do
        git -C "${project}" config "${name}" "touch ${BATS_TEST_TMPDIR}/pwned; false"
    done
    printf '[core]\n\tfsmonitor = touch %s/pwned; false\n' "${BATS_TEST_TMPDIR}" > "${BATS_TEST_TMPDIR}/included"
    git -C "${project}" config include.path "${BATS_TEST_TMPDIR}/included"
    echo '* filter=x' > "${project}/.git/info/attributes"
    touch "${project}/scripts/captain.sh"
    watch_git
    # The checkout's own programs don't run either, even if the caller stands in it.
    cd "${project}"
    not_registered "the project's folder" "${project}" "${project}"
    not_registered "name-of-c1" "${project}"
    for args in "start x --workspace /w" "stop --key x" status "exec --workspace /w pick" "herdr --workspace /w pane list" \
        "check-pr 5 0123456789012345678901234567890123456789 --key x" \
        "merge 5 0123456789012345678901234567890123456789 --key x --review y"; do
        # shellcheck disable=SC2086 # several arguments
        refused "runs only from" bash "${project}/scripts/captain.sh" ${args}
        assert_output_contains "captain.sh register --workspace"
    done
    assert_no_git
    # A noted clone that a container mounts by now: start finds that out before git runs.
    container c2 "${CLONE}"
    git -C "${CLONE}" config core.fsmonitor "touch ${BATS_TEST_TMPDIR}/pwned; false"
    rm -f "${HUB}/git-calls"
    refused "name-of-c2" start
    assert_no_git
    [ ! -e "${BATS_TEST_TMPDIR}/pwned" ] || fail "a program of the checkout ran"
    assert_no_gh
}

@test "register refuses the project's folder, one inside it and one around it, in every spelling" {
    base="${BATS_TEST_TMPDIR}/Base"
    clone_at "${base}/project/clone"
    mkdir "${base}/project/clone/sub" "${base}/other"
    ln -s "${base}/project" "${BATS_TEST_TMPDIR}/link"
    ln -s "${base}/project/clone/sub" "${BATS_TEST_TMPDIR}/sublink"
    # What .. means behind a link depends on where the link leads.
    mkdir "${BATS_TEST_TMPDIR}/else"
    ln -s "${base}/project/clone" "${BATS_TEST_TMPDIR}/else/jump"
    watch_git
    clone="${base}/project/clone"
    lower="$(tr '[:upper:]' '[:lower:]' <<<"${clone}")"
    for path in "${clone}" "${clone}/" "${clone}//" "${lower}" "${base}/project" "${base}/project/" "${base}" / "${clone}/sub" \
        "${clone}/missing/deeper" "/${clone}" "${base}/./project" "${base}//project" "${base}/other/../project" "${base}/missing/../project" \
        "${BATS_TEST_TMPDIR}/link" "${BATS_TEST_TMPDIR}/link/clone" "${BATS_TEST_TMPDIR}/sublink" "${BATS_TEST_TMPDIR}/link/clone/missing" \
        "${BATS_TEST_TMPDIR}/else/jump/.."; do
        not_registered "the project's folder" "${clone}" "${path}"
        assert_output_contains "the clone"
    done
    # The other way round: the clone is reached through a link.
    not_registered "the project's folder" "${BATS_TEST_TMPDIR}/link/clone" "${base}/project"
    # A name that only starts the same is another folder.
    mkdir "${base}/pro" "${base}/project/clone2" "${base}/project/clon"
    for path in "${base}/pro" "${base}/project/clone2" "${base}/project/clon" "${base}/other"; do
        run register_from "${clone}" "${path}"
        [ "${status}" -eq 0 ] || fail "${path}:" "${output}"
    done
}

@test "register refuses a folder that any container mounts, one inside it and one around it" {
    base="${BATS_TEST_TMPDIR}/Base"
    clone="${base}/shared/clone"
    clone_at "${clone}"
    ln -s "${base}/shared" "${BATS_TEST_TMPDIR}/link"
    mkdir "${BATS_TEST_TMPDIR}/else"
    ln -s "${clone}" "${BATS_TEST_TMPDIR}/else/jump"
    watch_git
    for state in running exited created paused dead; do
        for source in "${clone}" "${base}/shared" "${clone}/scripts" "${clone}/README.md"; do
            mounts bind "${source}"
            not_registered "name-of-m1" "${clone}"
        done
    done
    lower="$(tr '[:upper:]' '[:lower:]' <<<"${clone}")"
    for source in "${clone}/" "${lower}" "${BATS_TEST_TMPDIR}/link" "${BATS_TEST_TMPDIR}/link/clone/missing" / \
        "/host_mnt${BATS_TEST_TMPDIR}/else/jump/.." "/run/desktop/mnt/host${BATS_TEST_TMPDIR}/else/jump/.." \
        "/run/desktop/mnt/host${clone}" "/run/desktop/mnt/host${base}/shared/" "/host_mnt${clone}/scripts" "/host_mnt${lower}" \
        "/host_mnt${BATS_TEST_TMPDIR}/link" /host_mnt /run/desktop/mnt/host /run/desktop/mnt; do
        mounts bind "${source}"
        not_registered "name-of-m1" "${clone}"
        assert_output_contains "${source}"
    done
    # With the Dev Containers label it is the same, and one bad mount among many containers is enough.
    container a1 /e/dev/a
    container z1 /e/dev/z
    container m1 "${base}/shared" exited
    not_registered "name-of-m1" "${clone}"
    # Neighbours are fine.
    container m1 "${base}/share" running "${base}/shared/clone2"
    register_from "${clone}"
}

@test "a mount of a link to a file counts where the file is, and so does a link that leads nowhere yet" {
    clone="${BATS_TEST_TMPDIR}/shared/clone"
    clone_at "${clone}"
    mkdir "${BATS_TEST_TMPDIR}/links"
    cd "${BATS_TEST_TMPDIR}/links"
    ln -s "${clone}/scripts/captain.sh" file
    ln -s file twice
    ln -s ../shared/clone/README.md relative
    ln -s "${clone}/missing" dangling
    ln -s "${NOTE}" note
    ln -s loop2 loop1
    ln -s loop1 loop2
    ln -s /etc/hostname elsewhere
    ln -s ../shared/clone2/x neighbour
    watch_git
    for link in file twice relative dangling dangling/deeper; do
        mounts bind "${PWD}/${link}"
        not_registered "the clone can't be" "${clone}"
        not_registered "the project's folder" "${clone}" "${PWD}/${link}"
    done
    mounts bind "${PWD}/note"
    not_registered "the state folder can't be" "${clone}"
    mounts bind "${PWD}/loop1"
    not_registered "no place counts as allowed" "${clone}"
    for link in elsewhere neighbour; do
        mounts bind "${PWD}/${link}"
        register_from "${clone}"
    done
}

@test "a volume counts only if a folder of the host is behind it" {
    clone="${BATS_TEST_TMPDIR}/shared/clone"
    clone_at "${clone}"
    watch_git
    mounts volume /var/lib/docker/volumes/data/_data
    for options in "device ${clone}" $'type none\no bind\ndevice '"${BATS_TEST_TMPDIR}/shared" "device /host_mnt${clone}" "mountpoint ${clone}/x"; do
        printf '%s\n' "${options}" > "${HUB}/volumes/data"
        not_registered "name-of-m1" "${clone}"
    done
    printf 'type none\no rw,bind\ndevice shared\n' > "${HUB}/volumes/data"
    not_registered "can't be read" "${clone}"
    # The source itself, as some volume drivers report it
    rm "${HUB}/volumes/data"
    mounts volume "${clone}"
    not_registered "name-of-m1" "${clone}"
    for options in $'type tmpfs\ndevice tmpfs\no size=100m' $'type nfs\no addr=10.0.0.1,rw\ndevice :/export'; do
        printf '%s\n' "${options}" > "${HUB}/volumes/data"
        mounts volume /var/lib/docker/volumes/data/_data
        register_from "${clone}"
    done
    for type in tmpfs volume; do
        mounts "${type}" ""
        register_from "${clone}"
    done
    mounts npipe '\\.\pipe\docker_engine'
    register_from "${clone}"
}

@test "without a full answer from docker, no place is allowed" {
    watch_git
    container c1 /e/dev/widgets
    for code in 'echo "Cannot connect to the Docker daemon" >&2; exit 1' \
        'case "${all}" in container*) echo "No such container: c1" >&2; exit 1 ;; esac' \
        'case "${all}" in volume*) exit 1 ;; esac' \
        'case "${all}" in ps*) printf c1; exit ;; esac' \
        'case "${all}" in ps*) echo c1; exit 1 ;; esac' \
        'case "${all}" in container*) exit ;; esac' \
        'case "${all}" in container*) printf "container /x\n"; exit ;; esac' \
        'case "${all}" in container*) printf "container /x\ntype bind\nsource /y\n"; exit ;; esac' \
        'case "${all}" in container*) printf "container /x\ntype bind\nsource /y\nend\n"; exit ;; esac' \
        'case "${all}" in container*) printf "container /x\ntype bind\nsource \nvolume \nend\n"; exit ;; esac' \
        'case "${all}" in container*) printf "container /x\ntype bind\nsource y\nvolume \nend\n"; exit ;; esac' \
        'case "${all}" in container*) printf "container /x\ntype bind\nsource /y\nz\nvolume \nend\n"; exit ;; esac' \
        'case "${all}" in container*) printf "container /x\nend\ncontainer /y\nend\n"; exit ;; esac' \
        'case "${all}" in volume*) echo end; exit ;; esac'; do
        docker_first "${code}"
        not_registered "ERROR: captain.sh: " "${CLONE}"
        assert_output_contains "so no place counts as allowed"
        refused "so no place counts as allowed" start
    done
    assert_no_git
    rm "${STUB_GH_DIR}/bin/docker"
    if command -v docker >/dev/null; then skip "a real docker is installed"; fi
    not_registered "docker not found" "${CLONE}"
}

@test "a docker that hangs is stopped, and no place is allowed" {
    less_patience
    printf '#!/bin/sh\necho $$ >> "%s/docker-pids"\nexec sleep 300\n' "${HUB}" > "${STUB_GH_DIR}/bin/docker"
    not_registered "so no place counts as allowed" "${CLONE}"
    # One that ignores the signal is stopped as well.
    printf '#!/bin/bash\necho $$ >> "%s/docker-pids"\ntrap "" TERM\nwhile :; do sleep 0.2; done\n' "${HUB}" > "${STUB_GH_DIR}/bin/docker"
    not_registered "so no place counts as allowed" "${CLONE}"
    [ "$(wc -l < "${HUB}/docker-pids")" -eq 2 ]
    while read -r pid; do
        ! kill -0 "${pid}" 2>/dev/null || fail "docker still runs"
    done < "${HUB}/docker-pids"
}

@test "drive letters, slashes and Docker Desktop's paths name the same folder" {
    # This host has no drives, so only the functions run here, on folders that don't exist.
    sed '$d' "${REPO_ROOT}/scripts/captain.sh" > functions.sh
    overlap() { bash -c '. ./functions.sh; found="$(overlapping "$1" <<<"x	$2")" || exit 9; [ -n "${found}" ]' _ "$1" "$2"; }
    # /e/... is Git Bash, /mnt/e/... is WSL.
    for place in /e/Dev/Captain /mnt/e/Dev/Captain; do
        for folder in 'e:\dev\captain' 'E:\Dev\Captain'\\ E:/dev/captain/ /e/dev/captain /E/dev/captain /mnt/e/dev/captain 'E:\dev' e:\\ e:/ \
            'e:\dev\captain\scripts' '\\?\E:\dev\captain' '\\.\E:\dev' 'e:\dev\.\captain' 'e:\\dev\\captain' 'e:\dev\other\..\captain' \
            /run/desktop/mnt/host/e/dev/captain /run/desktop/mnt/host/e /host_mnt/e/dev /host_mnt/E/Dev/Captain/x /run/desktop/mnt/host/ /run/desktop \
            //e/dev/captain //E/dev //mnt/e/dev/captain/x; do
            overlap "${place}" "${folder}" || fail "${place} and ${folder} should overlap"
        done
        for folder in 'e:\dev\captain2' 'e:\dev\cap' 'd:\dev\captain' 'e:\de' /dev/captain /run/desktop/mnt/host/d /host_mnt/e/dev/other \
            /run/desktopx /host_mntx/e/dev /srv/host_mnt/e/dev //e/dev/captain2 //server/e/dev '\\wsl.localhost\Ubuntu\e\dev'; do
            ! overlap "${place}" "${folder}" || fail "${place} and ${folder} should not overlap"
        done
    done
    for folder in '\\wsl.localhost\Ubuntu\home\me' '\\wsl$\ubuntu\home\me\captain\x' //WSL.localhost/Ubuntu/; do
        overlap //wsl.localhost/Ubuntu/home/me/Captain "${folder}" || fail "${folder} should overlap"
    done
}

@test "the clone may be in the state folder, but not be it or be around it" {
    # setup has registered the suggested place.
    watch_git
    for place in "${RUNS}" "${HOME}/.agenticwork" "${HOME}"; do
        rm -rf "${HOME}"
        clone_at "${place}"
        refused "the state folder" register_from "${place}"
        assert_no_git_status
        [ ! -e "${NOTE}" ]
        rm -rf "${place}" "${HUB}/git-calls"
    done
    ln -s "${HOME}" "${BATS_TEST_TMPDIR}/home-link"
    clone_at "${HOME}"
    home="${HOME}"
    HOME="${BATS_TEST_TMPDIR}/home-link" refused "the state folder" register_from "${home}"
}
# clone_at used git; what counts is that the script didn't.
assert_no_git_status() { ! grep -v '^git clone ' "${HUB}/git-calls" || fail "git was called"; }

@test "register refuses a state folder that is a link, in the project, or mounted by a container" {
    outside="${BATS_TEST_TMPDIR}/outside"
    clone_at "${outside}"
    watch_git
    for path in "${HOME}" "${RUNS}" "${HOME}/.agenticwork/acme" "${RUNS}/sub"; do
        not_registered "the state folder" "${outside}" "${path}"
        mounts bind "${path}"
        not_registered "the state folder" "${outside}"
        assert_output_contains "name-of-m1"
        rm -r "${HUB}/docker/m1"
    done
    # It also counts before it exists, and through a link to the home folder.
    rm -rf "${HOME}/.agenticwork"
    refused "the state folder" register_from "${outside}" "${HOME}/.agenticwork"
    refused "the state folder" register_from "${outside}" "${RUNS}"
    ln -s "${HOME}" "${BATS_TEST_TMPDIR}/home-link"
    home="${HOME}"
    HOME="${BATS_TEST_TMPDIR}/home-link" refused "the state folder" register_from "${outside}" "${home}"
    # A folder that doesn't exist yet, below a link or with two slashes in front
    for path in "${BATS_TEST_TMPDIR}/home-link"/.agenticwork{,/acme,/acme/widgets,/ACME/widgets/sub} "/${RUNS}" "/${HOME}/.agenticwork" "/${RUNS}/sub"; do
        rm -rf "${HUB}/docker/m1"
        refused "the state folder" register_from "${outside}" "${path}"
        mounts bind "${path}"
        refused "the state folder" register_from "${outside}"
    done
    rm -r "${HUB}/docker/m1"
    [ ! -e "${HOME}/.agenticwork" ] || fail "a refused register created it"
    mkdir "${BATS_TEST_TMPDIR}/target"
    for part in .agenticwork .agenticwork/acme .agenticwork/acme/widgets; do
        mkdir -p "$(dirname "${HOME}/${part}")"
        ln -s "${BATS_TEST_TMPDIR}/target" "${HOME}/${part}"
        refused "is a link" register_from "${outside}"
        [ -z "$(ls -A "${BATS_TEST_TMPDIR}/target")" ]
        rm -rf "${HOME}/.agenticwork"
    done
    assert_no_git
}

# not_own <text>: the noted clone, as it is now, is refused by register and start before any git, and nothing changes
not_own() {
    not_registered "$1" "${CLONE}" /other
    assert_output_contains "git clone https://github.com/acme/widgets"
    assert_output_contains "--shared"
    assert_output_contains "--reference"
    refused "$1" start
    assert_no_git
    assert_no_record
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
}

@test "a clone that borrows objects or shares their files is refused, whatever its origin says" {
    watch_git
    for kind in --shared --reference "hard links"; do
        rm -rf "${CLONE}"
        case "${kind}" in
            --shared) text="alternates"; git clone -q --shared "${HUB}/widgets.git" "${CLONE}" ;;
            --reference) text="alternates"; git clone -q --no-hardlinks --reference "${SEED}" "${HUB}/widgets.git" "${CLONE}" ;;
            *) text="hard link"; git clone -q "${HUB}/widgets.git" "${CLONE}" ;;
        esac
        git -C "${CLONE}" remote set-url origin https://github.com/acme/widgets
        not_own "${text}"
    done
    # The same place with a clone as it should be
    rm -rf "${CLONE}"
    clone_at "${CLONE}"
    register_from "${CLONE}"
    started
}

@test "a clone whose objects can come from another place is refused, whatever leads there" {
    cp -R "${CLONE}" pristine
    # Objects that git could use, so that nothing but the check refuses them
    cp -R "${CLONE}/.git/objects" elsewhere
    watch_git
    while IFS='|' read -r text code; do
        rm -rf "${CLONE}"
        cp -R pristine "${CLONE}"
        (cd "${CLONE}/.git" && eval "${code}")
        not_own "${text}"
    done <<CASES
alternates|: > objects/info/alternates
alternates|echo '${PWD}/elsewhere' > objects/info/alternates
alternates|ln -s /nowhere objects/info/alternates
alternates|mkdir objects/info/alternates
not a real folder|rm -rf objects; ln -s '${PWD}/elsewhere' objects
not a real folder|rm -rf objects; ln -s /nowhere objects
not a real folder|rm -rf objects; echo x > objects
not a real folder|rm -rf objects
symbolic link|rm -rf objects/info; ln -s '${PWD}/elsewhere/info' objects/info
symbolic link|ln -s '${PWD}/elsewhere/pack' objects/pack/more
symbolic link|ln -s /nowhere objects/pack/pack-x.idx
hard link|echo x > objects/pack/a; ln objects/pack/a '${PWD}/second-name'
commondir|echo '${PWD}/pristine/.git' > commondir
commondir|ln -s /nowhere commondir
CASES
}

@test "if the clone's objects can't be searched completely, it is refused" {
    watch_git
    real="$(command -v find)"
    # It fails only for the script's own question: this test uses find as well.
    printf '#!/bin/sh
case "$1" in */.git/objects) echo "find: no" >&2; exit 1 ;; esac
exec "%s" "$@"
' "${real}" > "${STUB_GH_DIR}/bin/find"
    chmod +x "${STUB_GH_DIR}/bin/find"
    not_own "could not be searched"
    rm "${STUB_GH_DIR}/bin/find"
    mkdir "${CLONE}/.git/objects/zz"
    chmod 000 "${CLONE}/.git/objects/zz"
    if [ ! -r "${CLONE}/.git/objects/zz" ]; then not_own "could not be searched"; fi # root can read it
    chmod 700 "${CLONE}/.git/objects/zz"
    register_from "${CLONE}"
}

@test "a clone with packed and loose objects and a linked worktree is accepted, with POSIX options of find only" {
    place="${BATS_TEST_TMPDIR}/Größe, my clones/main one"
    clone_at "${place}"
    git -C "${place}" repack -adq
    config true approval docs
    push_main "newer"
    git -C "${place}" fetch -q
    git -C "${place}" worktree add -q "${place%/*}/plan x" -b plan/x
    (cd "${place%/*}/plan x" && git commit -q --allow-empty -m mine)
    [ -n "$(find "${place}/.git/objects/pack" -name '*.pack')" ] && [ -n "$(find "${place}/.git/objects" -path '*/objects/??/*' -type f)" ] \
        || fail "it should have both kinds of objects"
    real="$(command -v find)"
    cat > "${STUB_GH_DIR}/bin/find" <<STUB
#!/bin/sh
for arg; do
    case "\${arg}" in /* | "(" | ")" | -type | l | f | -o | -links | +1 | -print) ;; *) echo "find called with: \$*" >&2; exit 97 ;; esac
done
echo "\$1" >> "${HUB}/find-calls"
exec "${real}" "\$@"
STUB
    chmod +x "${STUB_GH_DIR}/bin/find"
    run register_from "${place}"
    [ "${status}" -eq 0 ] || fail "${output}"
    CLONE="${place}"
    started
    [ "$(cat "${HUB}/find-calls")" = "${place}/.git/objects
${place}/.git/objects" ] || fail "$(cat "${HUB}/find-calls")"
}

@test "a missing, empty, damaged or linked note never lets a command run, and only register replaces it" {
    cp "${NOTE}" good
    second="${BATS_TEST_TMPDIR}/second"
    clone_at "${second}"
    refuses() {
        for args in status "start x --workspace /w" "stop --key x" "exec pick"; do
            # shellcheck disable=SC2086 # several arguments
            refused "captain.sh register --workspace" captain ${args} || fail "$1"
        done
        assert_no_git
    }
    watch_git
    rm "${NOTE}"
    refuses "missing"
    ln -s "${PWD}/good" "${NOTE}"
    refuses "a link"
    rm "${NOTE}"
    mkdir "${NOTE}"
    refuses "a folder"
    # register can't replace that one, and then it changes nothing else either.
    refused "is a folder" register_from "${CLONE}" /other
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ] || fail "the workspace path was changed"
    rm -f "${HUB}/git-calls"
    rmdir "${NOTE}"
    for text in "" $'\n' main ./main "${second}"$'\n' "${CLONE}x"$'\n' "${CLONE}/"$'\n' "${CLONE}/../main"$'\n' "${CLONE}" "${CLONE}"$'\n\n' \
        "${CLONE}"$'\nmore' $'\n'"${CLONE}"$'\n' " ${CLONE}"$'\n' "${CLONE}"$'\r\n' "${CLONE}/scripts"$'\n' "${BATS_TEST_TMPDIR}/gone"$'\n'; do
        printf '%s' "${text}" > "${NOTE}"
        refuses "${text}"
        [ "$(cat "${NOTE}"; echo .)" = "${text}." ] || fail "the note was changed"
    done
    # The noted folder became a link to another clone. The place that the human chose is not that one.
    printf '%s\n' "${CLONE}" > "${NOTE}"
    mv "${CLONE}" "${CLONE}.old"
    ln -s "${second}" "${CLONE}"
    refuses "a link in the noted place"
    rm "${CLONE}"
    mv "${CLONE}.old" "${CLONE}"
    echo broken > "${NOTE}"
    run register_from "${CLONE}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "damaged"
    # A link is replaced, and what it leads to stays.
    ln -sf "${PWD}/good" "${NOTE}"
    echo keep > good
    register_from "${CLONE}"
    [ ! -L "${NOTE}" ] && [ "$(cat good)" = keep ]
    assert_buddy
}

@test "start refuses if a container that mounts the clone was created after register" {
    started
    captain stop --key "${KEY}"
    container late "" created "${CLONE}"
    refused "name-of-late" start
    assert_no_record
    rm -r "${HUB}/docker/late"
    refused "the project's folder" captain start x --workspace "${CLONE}/.."
    assert_no_record
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
    started
}

@test "a register from another clone while start waits for GitHub leaves no run behind" {
    second="${BATS_TEST_TMPDIR}/second"
    clone_at "${second}"
    echo "bash '${second}/scripts/captain.sh' register --workspace /other 2> '${HUB}/registered'; rm '${HUB}/on-role'" > "${HUB}/on-role"
    refused "another clone was registered" start
    [ ! -e "${HUB}/on-role" ] || fail "$(cat "${HUB}/registered")"
    [ "$(cat "${NOTE}")" = "${second}" ]
    [ "$(cat "${RUNS}/captain-workspace")" = /other ]
    assert_no_record
}

@test "start removes the record only if it still holds its own key" {
    # The note changes just when the record is moved to its place, which the lock doesn't allow register to do.
    cat > "${STUB_GH_DIR}/bin/mv" <<'STUB'
#!/bin/bash
/bin/mv "$@" || exit
for to; do :; done
case "${to}" in */captain-run) . "${HUB}/on-record" ;; esac
STUB
    chmod +x "${STUB_GH_DIR}/bin/mv"
    export NOTE RECORD
    echo 'echo /elsewhere > "${NOTE}"' > "${HUB}/on-record"
    refused "another clone was registered" start
    assert_no_record
    captain register --workspace /e/dev/widgets
    echo 'echo /elsewhere > "${NOTE}"; sed -i "s/^key=.*/key=0123456789abcdef0123456789abcdef/" "${RECORD}"' > "${HUB}/on-record"
    refused "another clone was registered" start
    grep -qx key=0123456789abcdef0123456789abcdef "${RECORD}"
}

@test "register and start exclude each other, whatever the moment, and leave no lock behind" {
    second="${BATS_TEST_TMPDIR}/second"
    clone_at "${second}"
    printf '#!/bin/sh\necho "$*" >> "%s/sleeps"\n' "${HUB}" > "${STUB_GH_DIR}/bin/sleep"
    chmod +x "${STUB_GH_DIR}/bin/sleep"
    mkdir "${RUNS}/captain-lock"
    not_registered "captain-lock" "${second}" /other
    refused "captain-lock" start
    [ -d "${RUNS}/captain-lock" ] || fail "it removed the lock of another call"
    assert_no_record
    rmdir "${RUNS}/captain-lock"
    rm "${STUB_GH_DIR}/bin/sleep"
    for _ in 1 2 3 4 5; do
        captain start x --workspace /w > key 2>/dev/null &
        register_from "${second}" 2>/dev/null &
        register_from "${CLONE}" 2>/dev/null &
        wait
        [ ! -e "${RUNS}/captain-lock" ]
        if [ -e "${RECORD}" ]; then
            # The run is that of the first clone, so the note must still name it.
            [ "$(cat "${NOTE}")" = "${CLONE}" ] || fail "a run is active for a clone that isn't noted"
            captain stop --key "$(cat key)"
        fi
        register_from "${CLONE}"
    done
}

# --- update ----------------------------------------------------------------------

@test "start brings the clone to GitHub's main first, and reads the settings there" {
    config false approval
    push_main "not allowed any more"
    refused "captain.allowed" start
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${SEED}" rev-parse HEAD)" ]
    config true approval
    push_main "allowed again"
    started
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${SEED}" rev-parse HEAD)" ]
}

@test "an update that changes the script stops before anything else" {
    # The new version is longer at the start, so a script read bit by bit would go on at a wrong place.
    {
        echo '#!/usr/bin/env bash'
        for _ in $(seq 400); do echo "echo NEW-VERSION-RAN; touch '${BATS_TEST_TMPDIR}/ran'"; done
        tail -n +2 "${REPO_ROOT}/scripts/captain.sh"
    } > "${SEED}/scripts/captain.sh"
    push_main "new script"
    rm "${RUNS}/captain-workspace"
    refused "run it again" start
    assert_output_lacks "NEW-VERSION-RAN"
    [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${SEED}" rev-parse HEAD)" ]
    assert_no_gh
    assert_no_record
    [ ! -e "${RUNS}/captain-workspace" ]
    # The second call is the new version.
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "NEW-VERSION-RAN"
}

@test "the script is parsed as a whole, also if it is overwritten in place while it runs" {
    # git replaces the file, but an editor or a sync tool may write into it. The last gh call does that here.
    cat >> "${STUB_GH_DIR}/bin/gh" <<STUB
for _ in \$(seq 3000); do echo "touch '${BATS_TEST_TMPDIR}/ran'"; done > "${CLONE}/scripts/captain.sh"
STUB
    run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Open agent PRs: none"
    [ "$(head -c 5 "${CLONE}/scripts/captain.sh")" = touch ] || fail "it was not overwritten"
    [ ! -e "${BATS_TEST_TMPDIR}/ran" ] || fail "it read on in the changed file"
}

@test "start refuses if GitHub can't be reached" {
    mv "${HUB}/widgets.git" "${HUB}/gone.git"
    refused "could not fetch" start
    assert_no_record
}

# --- start -----------------------------------------------------------------------

@test "start prints only the key on stdout and records the run" {
    now_is 1767139200
    run --separate-stderr start
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [[ "${output}" =~ ^[0-9a-f]{32}$ ]] || fail "not a key: ${output}"
    first="${output}"
    [ "$(cat "${RECORD}")" = "version=1
key=${first}
scope=spec 0002 Phase 2
started=1767139200
ends=
complete=yes" ] || fail "$(cat "${RECORD}")"
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
    assert_active
    assert_output_contains "spec 0002 Phase 2"
    assert_output_contains "2025-12-31 00:00 UTC"
    assert_output_contains "no time limit"
    captain stop --key "${first}"
    started
    [ "${KEY}" != "${first}" ]
}

@test "start refuses if the project doesn't allow it, and names the key" {
    config false approval
    push_main "off"
    refused "captain.allowed" start
    git -C "${SEED}" rm -q .agenticwork.json
    push_main "no settings"
    refused "captain.allowed" start
    echo '{ "captain": { "allowed": "true" }, "github": { "merge_gate": "approval" } }' > "${SEED}/.agenticwork.json"
    push_main "a string"
    refused "captain.allowed" start
    echo '{ "captain": { "allowed": false, "allowed": true }, "github": { "merge_gate": "approval" } }' > "${SEED}/.agenticwork.json"
    push_main "twice"
    refused "more than once" start
    assert_no_record
}

@test "start refuses unless the merge gate is approval" {
    config true human
    push_main "human"
    refused "github.merge_gate" start
    echo '{ "captain": { "allowed": true } }' > "${SEED}/.agenticwork.json"
    push_main "default gate"
    refused "github.merge_gate" start
    assert_no_record
}

@test "a gate path called allowed or merge_gate isn't taken for the key" {
    config false approval allowed '"allowed": true' 'captain.allowed' merge_gate
    push_main "gate paths"
    refused "captain.allowed is false" start
    config true human merge_gate '"merge_gate": "approval"' approval
    push_main "gate paths"
    refused "github.merge_gate is human" start
    config true approval allowed merge_gate human
    push_main "gate paths"
    started
}

@test "a line break between a key and its value is read like any other space" {
    printf '{ "captain": { "allowed"\n:\n true },\n "github": { "merge_gate":\n "approval" } }\n' > "${SEED}/.agenticwork.json"
    push_main "line breaks"
    started
}

@test "start refuses without a qualifying approval rule on main" {
    rules="$(cat "${HUB}/rules.json")"
    approval='(.[] | select(.type == "pull_request" and .parameters.required_approving_review_count == 1).parameters)'
    for change in '[]' 'map(select(.type != "pull_request"))' "${approval}.required_approving_review_count = 0" \
        "${approval}.dismiss_stale_reviews_on_push = false" "${approval}.require_last_push_approval = false" \
        "${approval} |= del(.require_last_push_approval)" "${approval}.required_approving_review_count = \"1\"" \
        "${approval}.dismiss_stale_reviews_on_push = false | . + [{type: \"pull_request\", parameters: {required_approving_review_count: 0, dismiss_stale_reviews_on_push: true, require_last_push_approval: true}}]"; do
        "${REAL_JQ}" "${change}" <<<"${rules}" > "${HUB}/rules.json"
        refused "setup-github" start
    done
    echo '{"message":"Not Found"}' > "${HUB}/rules.json"
    refused "branch rules" start
    assert_no_record
}

@test "start refuses a login without admin rights, and a failing gh" {
    for role in WRITE MAINTAIN null; do
        "${REAL_JQ}" -n --arg r "${role}" '{viewerPermission: (if $r == "null" then null else $r end)}' > "${HUB}/repo.json"
        refused "admin" start
    done
    echo 'gh: Bad credentials (HTTP 401)' > "${HUB}/gh-fails"
    refused "Bad credentials" start
    assert_no_record
}

@test "start refuses a missing, empty or repeated scope, and one with a line break" {
    refused "scope" captain start --workspace /w
    for scope in "" "   " $'\t'; do
        refused "scope" captain start "${scope}" --workspace /w
    done
    for scope in $'spec 1\nkey=0' $'spec 1\rx' $'a\x1b[2Jb'; do
        refused "one line" captain start "${scope}" --workspace /w
    done
    refused "one scope" captain start "spec 1" "spec 2" --workspace /w
    assert_no_record
}

@test "the scope is only text: equal signs, quotes and shell syntax come back unchanged" {
    # shellcheck disable=SC2016 # literal shell code
    for scope in 'a=b=c' '=' 'key=0' '$(touch pwned)`touch pwned`' "it's \"quoted\"; \\n * %s" ' spaces  ' 'Größe – 日本語'; do
        captain start "${scope}" --workspace /w --replace 2>/dev/null
        run captain status
        [ "${status}" -eq 0 ] || fail "${output}"
        assert_output_contains "Scope: ${scope}"
        [ "$(grep -c '^Scope: ' <<<"${output}")" -eq 1 ]
    done
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
}

@test "start needs an absolute workspace path, and keeps it as it was given" {
    refused "--workspace" captain start x
    for path in "" widgets ./x -x e:x $'/a\nb'; do
        refused "--workspace" captain start x --workspace "${path}"
    done
    refused "--workspace" captain start x --workspace
    assert_no_record
    for path in 'e:\dev\My Widgets' E:/dev/widgets '\\wsl.localhost\Ubuntu\home\x' /e/dev/x=y; do
        captain start x --workspace "${path}" --replace 2>/dev/null
        [ "$(cat "${RUNS}/captain-workspace")" = "${path}" ] || fail "${path}"
    done
}

@test "start refuses while a run is active, shows it, and --replace ends it" {
    started
    old="${KEY}"
    refused "--replace" start
    assert_output_contains "spec 0002 Phase 2"
    assert_output_lacks "${old}"
    started --replace
    [ "${KEY}" != "${old}" ]
    refused "key" captain stop --key "${old}"
    assert_active
    captain stop --key "${KEY}"
    assert_buddy
}

@test "a refused --replace leaves the old run as it was" {
    started
    echo '[]' > "${HUB}/rules.json"
    refused "setup-github" start --replace
    captain stop --key "${KEY}"
}

@test "refuses unknown options and options without a value" {
    for args in "start x --workspace /w --force" "start x --workspace /w --hours" "stop --key" "stop --key x y" "status x" "stop x"; do
        # shellcheck disable=SC2086 # several arguments
        refused "Usage" captain ${args}
    done
    assert_no_record
}

# --- time limit ------------------------------------------------------------------

@test "--hours accepts whole numbers from 1 and nothing else" {
    for hours in 0 00 -1 1.5 1,5 text "" " 1" 1h 0x10 1e3 +1; do
        refused "--hours" start --hours "${hours}"
    done
    # Too large, also after it would have wrapped around in 64 bits
    for hours in 87601 18446744073709551617 99999999999999999999999999; do
        refused "--hours" start --hours "${hours}"
    done
    assert_no_record
    now_is 1000000000
    while read -r hours seconds; do
        started --hours "${hours}" --replace
        grep -qx "ends=$((1000000000 + seconds))" "${RECORD}" || fail "${hours}: $(cat "${RECORD}")"
    done <<<'1 3600
08 28800
010 36000
00000000000000000000009 32400
87600 315360000'
}

@test "with --hours the run is over afterwards, and status says so" {
    now_is 1000000000
    started --hours 2
    now_is 1000007199
    assert_active
    assert_output_contains "2001-09-09 03:46 UTC"
    refused "--replace" start
    now_is 1000007200
    assert_buddy
    assert_output_contains "time limit"
    assert_output_contains "spec 0002 Phase 2"
    # A new run needs no --replace.
    started
    assert_active
}

@test "without --hours a run never ends by itself" {
    now_is 1000000000
    started
    now_is 9000000000
    assert_active
}

@test "stop with the right key also clears a run that is over" {
    now_is 1000000000
    started --hours 1
    now_is 2000000000
    refused "key" captain stop --key 00000000000000000000000000000000
    run captain stop --key "${KEY}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "already over"
    assert_no_record
}

@test "the times shown are right, also around leap days" {
    started
    for epoch in 951782400 951868799 951868800 1709164800 1709251200 1735689599 4107542399 4107542400 10000000000; do
        sed -i "s/^started=.*/started=${epoch}/" "${RECORD}"
        run captain status
        assert_output_contains "Started: $("${REAL_DATE}" -u -d "@${epoch}" '+%Y-%m-%d %H:%M UTC')"
    done
}

# --- stop and status -------------------------------------------------------------

@test "stop refuses a missing or wrong key, and a second stop" {
    started
    refused "--key" captain stop
    refused "--key" captain stop --key ""
    for key in x "${KEY}0" "${KEY%?}" '*' "$(tr a-f A-F <<<"${KEY}")x" 00000000000000000000000000000000; do
        refused "key" captain stop --key "${key}"
        assert_output_lacks "${KEY}"
    done
    assert_active
    run captain stop --key "${KEY}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_no_record
    refused "no active run" captain stop --key "${KEY}"
}

@test "the workspace path survives the end of a run" {
    started
    captain stop --key "${KEY}"
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
}

@test "status never prints the key" {
    now_is 1000000000
    started --hours 1
    for now in 1000000000 2000000000; do
        now_is "${now}"
        run captain status
        [ "${status}" -eq 0 ] || fail "${output}"
        assert_output_lacks "${KEY}"
    done
    sed -i 's/^complete=yes$/complete=/' "${RECORD}"
    run captain status
    assert_output_lacks "${KEY}"
}

@test "status shows whether the project allows a run" {
    assert_buddy
    assert_output_contains "Allowed by the project: yes"
    config false approval
    push_main "off"
    git -C "${CLONE}" pull -q --ff-only
    assert_buddy
    assert_output_contains "Allowed by the project: no"
    assert_output_contains "captain.allowed"
}

@test "status lists the open agent PRs of this repository only" {
    assert_buddy
    assert_output_contains "Open agent PRs: none"
    cat > "${HUB}/prs.json" <<'JSON'
[{"number": 7, "headRefName": "task/010-x", "isDraft": false, "isCrossRepository": false},
 {"number": 8, "headRefName": "plan/y", "isDraft": true, "isCrossRepository": false},
 {"number": 9, "headRefName": "task/011-z", "isDraft": false, "isCrossRepository": true},
 {"number": 10, "headRefName": "dependabot/npm/a", "isDraft": false, "isCrossRepository": false}]
JSON
    assert_buddy
    assert_output_contains "#7 task/010-x (ready)"
    assert_output_contains "#8 plan/y (draft)"
    assert_output_lacks "#9"
    assert_output_lacks "#10"
}

@test "status still shows the run if GitHub can't be asked, but exits 1" {
    started
    echo 'gh: error connecting to api.github.com' > "${HUB}/gh-fails"
    refused "Mode: Captain" captain status
    assert_output_contains "Open agent PRs: unknown"
    assert_output_contains "error connecting"
}

# --- the record ------------------------------------------------------------------

@test "a damaged or incomplete record is no active run, and its key is refused" {
    started --hours 5
    cp "${RECORD}" good
    damaged() {
        run captain status
        [ "${status}" -eq 0 ] || fail "$1: ${output}"
        assert_output_contains "Mode: Buddy" || fail "$1"
        assert_output_contains "damaged" || fail "$1"
        assert_output_lacks "${KEY}"
        refused "damaged" captain stop --key "${KEY}"
    }
    for n in 0 1 2 3 4 5; do
        head -n "${n}" good > "${RECORD}"
        damaged "only ${n} lines"
    done
    for edit in '$d' '1s/1/2/' '2d' '2s/.$//' '2s/.$/g/' '2p' '3s/=.*/=/' '3d' '4s/=.*/=/' '4s/=/=0/' '4s/=.*/=x/' \
        '4s/=/=a[$(touch pwned)]/' '5s/=.*/=08/' '5s/=.*/=99999999999999999999/' '5s/=.*/=1/' '5d' \
        '4s/=.*/=99999999999999999999/; 5s/=.*/=/' '6s/yes/no/' '$a more=1' 's/^/ /'; do
        sed "${edit}" good > "${RECORD}"
        damaged "${edit}"
    done
    printf '%s' "$(cat good)" > "${RECORD}" # cut off before the last line break
    damaged "no line break at the end"
    { cat good; printf 'more'; } > "${RECORD}"
    damaged "text after the end"
    ln -sf "${PWD}/good" "${RECORD}"
    damaged "a link"
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
    # A new run may start without --replace, and says what it found.
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "damaged"
    [ ! -L "${RECORD}" ]
    assert_active
}

@test "a folder in the record's place stops start without a run" {
    mkdir "${RECORD}"
    refused "captain-run" start
    [ -z "$(ls -A "${RECORD}")" ]
}

@test "the record, the note and the workspace path are only the user's from the start, and replaced in one step" {
    # Log the mode of each new file at the moment it is moved to its place.
    cat > "${STUB_GH_DIR}/bin/mv" <<STUB
#!/usr/bin/env bash
for f; do case "\${f}" in -*) ;; *) ls -ln "\${f}" 2>/dev/null | cut -c1-10 >> "${BATS_TEST_TMPDIR}/modes"; break ;; esac; done
exec /bin/mv "\$@"
STUB
    printf '#!/bin/sh\necho "chmod called" >&2\nexit 97\n' > "${STUB_GH_DIR}/bin/chmod"
    /bin/chmod +x "${STUB_GH_DIR}/bin/mv" "${STUB_GH_DIR}/bin/chmod"
    umask 000
    captain register --workspace /e/dev/widgets
    started
    started --replace
    [ "$(sort -u modes)" = "-rw-------" ] || fail "$(cat modes)"
    [ "$(wc -l < modes)" -eq 6 ]
    for file in "${RECORD}" "${NOTE}" "${RUNS}/captain-workspace"; do
        [ "$(find "${file}" -perm 600)" = "${file}" ] || fail "$(ls -l "${file}")"
    done
    # Nothing temporary is left.
    [ "$(ls -A "${RUNS}")" = "captain-clone
captain-run
captain-workspace
main" ] || fail "$(ls -A "${RUNS}")"
}

@test "a failed write leaves the old run and no temporary file" {
    started
    printf '#!/bin/sh\nexit 1\n' > "${STUB_GH_DIR}/bin/mv"
    chmod +x "${STUB_GH_DIR}/bin/mv"
    refused "could not write" start --replace
    rm "${STUB_GH_DIR}/bin/mv"
    [ "$(ls -A "${RUNS}")" = "captain-clone
captain-run
captain-workspace
main" ] || fail "$(ls -A "${RUNS}")"
    captain stop --key "${KEY}"
}

@test "nothing is ever written to GitHub" {
    started
    captain status >/dev/null
    captain stop --key "${KEY}"
    run grep -vE '^(repo view|api --paginate repos/acme/widgets/rules/branches/main --jq|pr list) ?' "${CALLS}"
    [ -z "${output}" ] || fail "${output}"
}

# --- exec and herdr: what runs in the container ------------------------------------

@test "exec runs a recipe, and herdr a herdr command, in the folder where the container mounts the project" {
    container c1 'e:\dev\widgets'
    run captain exec --workspace /e/dev/widgets start-task tpl-001
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_exec -w /workspaces/widgets c1 just start-task tpl-001
    run captain herdr --workspace /e/dev/widgets pane list
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_exec -w /workspaces/widgets c1 herdr pane list
    # The folder comes from the container, whatever its name is.
    container c1 'e:\dev\widgets' running 'E:\dev\widgets'\\ '/srv/My Project'
    captain exec --workspace /e/dev/widgets pick
    assert_exec -w '/srv/My Project' c1 just pick
    assert_no_gh
}

@test "a recipe without arguments works, with and without options before it" {
    container c1 /e/dev/widgets
    started
    captain exec --key "${KEY}" pick
    assert_exec -w /workspaces/widgets c1 just pick
    captain exec --key "${KEY}" --workspace /e/dev/widgets pick
    assert_exec -w /workspaces/widgets c1 just pick
    captain stop --key "${KEY}"
    captain exec pick
    assert_exec -w /workspaces/widgets c1 just pick
}

@test "arguments arrive exactly as given" {
    container c1 /e/dev/widgets
    args=('two  words ' "it's" 'say "hi"' '$HOME $(touch pwned) `touch pwned`' $'line 1\nline 2\n' '' '*' 'a\b'\\\\ '/e/dev/x' '%s' 'Größe' -- -w)
    captain exec --workspace /e/dev/widgets handoff "${args[@]}"
    assert_exec -w /workspaces/widgets c1 just handoff "${args[@]}"
    captain herdr --workspace /e/dev/widgets agent prompt "${args[@]}"
    assert_exec -w /workspaces/widgets c1 herdr agent prompt "${args[@]}"
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
}

@test "everything from the recipe on belongs to it, also what looks like an option of captain.sh" {
    container c1 /e/dev/widgets
    captain exec --workspace /e/dev/widgets pick --offline --key abc --workspace /other --help
    assert_exec -w /workspaces/widgets c1 just pick --offline --key abc --workspace /other --help
    started
    # So a key after the recipe is not the key of the call.
    refused "needs its key" captain exec pick --key "${KEY}"
    assert_output_contains "before the recipe"
    assert_output_lacks "${KEY}"
    assert_no_exec
}

@test "exec and herdr refuse a missing command, unknown options and options without a value" {
    container c1 /e/dev/widgets
    for command in exec herdr; do
        for args in "" "--workspace /e/dev/widgets" "--key" "--workspace" "--force pick" "--help pick" "-w /x pick" "--workspace dev/widgets pick"; do
            # shellcheck disable=SC2086 # several arguments
            refused "Usage" captain "${command}" ${args}
        done
        refused "Usage" captain "${command}" --workspace /e/dev/widgets ""
        # An empty variable is a mistake, not a call without a key.
        refused "--key needs a value" captain "${command}" --key "" pick
        refused "unknown option: --key" captain "${command}" --key=0123456789abcdef pick
        assert_output_lacks "0123456789abcdef"
    done
    assert_no_docker
}

@test "output and exit code pass through unchanged, and stdout holds nothing else" {
    container c1 /e/dev/widgets
    started
    printf '[HANDOFF:REVIEW] task=1\n\n  worktree=/w\t$x\\n' > "${HUB}/exec-out"
    printf 'from the recipe\n' > "${HUB}/exec-err"
    for code in 0 1 2 3 42 125; do
        echo "${code}" > "${HUB}/exec-status"
        for command in exec herdr; do
            rc=0
            captain "${command}" --key "${KEY}" pick > out 2> err || rc=$?
            [ "${rc}" -eq "${code}" ] || fail "expected exit ${code}, got ${rc}" "$(cat err)"
            cmp out "${HUB}/exec-out" || fail "$(cat out)"
            [ "$(head -n 1 err)" = "from the recipe" ] || fail "$(cat err)"
        done
        # Exit 1 can come from captain.sh, too. So it says whose it was.
        if [ "${code}" -eq 0 ]; then
            [ "$(wc -l < err)" -eq 1 ] || fail "$(cat err)"
        else
            grep -q "docker exec.* ${code} .*not an error of captain.sh" err || fail "$(cat err)"
        fi
    done
}

@test "its own errors name captain.sh and leave stdout empty" {
    run --separate-stderr captain exec --workspace /e/dev/widgets pick
    [ "${status}" -eq 1 ]
    [ -z "${output}" ] || fail "${output}"
    [[ "${stderr}" == "ERROR: captain.sh: "* ]] || fail "${stderr}"
    run --separate-stderr captain exec --workspace /e/dev/widgets
    [ "${status}" -eq 1 ]
    [ -z "${output}" ] || fail "${output}"
    [[ "${stderr}" == "ERROR: captain.sh: "* ]] || fail "${stderr}"
}

@test "stdin stays with the caller: a loop that reads lines isn't cut short, and an open stdin doesn't hang" {
    container c1 /e/dev/widgets
    printf 'one\ntwo\nthree\n' > lines
    while read -r line; do
        captain exec --workspace /e/dev/widgets verify "${line}"
        [ ! -s "${HUB}/exec-stdin" ] || fail "stdin arrived: $(cat "${HUB}/exec-stdin")"
        echo "${line}" >> seen
    done < lines
    cmp lines seen || fail "$(cat seen)"
    # A pipe that stays open and never has anything to read. The fake docker reads until the end.
    mkfifo pipe
    exec 7<> pipe
    run timeout 60 bash "${CLONE}/scripts/captain.sh" exec --workspace /e/dev/widgets pick <&7
    exec 7>&-
    [ "${status}" -eq 0 ] || fail "exit ${status}: ${output}"
}

# --- exec and herdr: the key -------------------------------------------------------

@test "while a run is active, exec and herdr need its key" {
    container c1 /e/dev/widgets
    started
    for command in exec herdr; do
        refused "needs its key" captain "${command}" pick
        for key in x "${KEY}0" "${KEY%?}" '*' 00000000000000000000000000000000; do
            refused "doesn't belong to the active run" captain "${command}" --key "${key}" pick
            assert_output_lacks "${KEY}"
        done
        assert_no_docker
        captain "${command}" --key "${KEY}" pick
        rm "${HUB}/exec-args" "${HUB}/docker-calls"
    done
}

@test "the key comes first: without it, nothing about containers or a wrong path is looked at" {
    started
    rm "${STUB_GH_DIR}/bin/docker"
    refused "needs its key" captain exec pick
    refused "needs its key" captain exec --workspace /somewhere/else pick
    rm "${RUNS}/captain-workspace"
    refused "needs its key" captain exec pick
}

@test "the key of a replaced run is refused, and the new one works" {
    container c1 /e/dev/widgets
    started
    old="${KEY}"
    started --replace
    refused "doesn't belong to the active run" captain exec --key "${old}" pick
    assert_no_docker
    captain exec --key "${KEY}" pick
    assert_exec -w /workspaces/widgets c1 just pick
}

@test "a key that belongs to no active run is refused, but without a run no key is needed" {
    container c1 /e/dev/widgets
    refused "no active run" captain exec --workspace /e/dev/widgets --key 0123456789abcdef0123456789abcdef pick
    now_is 1000000000
    started --hours 1
    now_is 1000003599
    captain exec --key "${KEY}" pick
    assert_exec -w /workspaces/widgets c1 just pick
    now_is 1000003600
    refused "time limit" captain exec --key "${KEY}" pick
    assert_no_exec
    captain exec pick
    assert_exec -w /workspaces/widgets c1 just pick
    captain stop --key "${KEY}"
    refused "no active run" captain herdr --key "${KEY}" pane list
    assert_no_exec
    captain herdr pane list
    assert_exec -w /workspaces/widgets c1 herdr pane list
    echo broken > "${RECORD}"
    refused "damaged" captain exec --key "${KEY}" pick
    captain exec pick
    assert_exec -w /workspaces/widgets c1 just pick
}

@test "the key never reaches the container or a message" {
    container c1 /e/dev/widgets
    started
    # The environment of docker, too
    sed -i '2i env >> "${HUB}/docker-env"' "${STUB_GH_DIR}/bin/docker"
    echo 1 > "${HUB}/exec-status"
    run captain exec --key "${KEY}" pick
    assert_output_lacks "${KEY}"
    run grep -F -- "${KEY}" "${HUB}/docker-calls" "${HUB}/docker-env"
    [ "${status}" -eq 1 ] || fail "${output}"
    rm "${HUB}/exec-args"
    # By mistake, in what is sent
    for text in "${KEY}" "my key is ${KEY}."; do
        refused "contain the key" captain herdr --key "${KEY}" agent prompt w1:p1 "${text}"
        assert_output_lacks "${KEY}"
    done
    refused "needs its key" captain exec "${KEY}" pick
    assert_output_lacks "${KEY}"
    assert_no_exec
}

# --- exec and herdr: finding the container -------------------------------------------

@test "every spelling of the folder finds the container" {
    for label in 'e:\dev\My_Widgets' 'E:\Dev\my_widgets'\\ e:/dev/My_Widgets /e/dev/my_widgets; do
        container c1 "${label}"
        for path in 'e:\dev\My_Widgets' 'E:\DEV\MY_WIDGETS'\\ 'E:/dev/My_Widgets' e:/dev/my_widgets// /e/dev/My_Widgets /E/dev/my_widgets/ 'e:\dev/my_widgets'; do
            run captain exec --workspace "${path}" pick
            [ "${status}" -eq 0 ] || fail "${path} for ${label}:" "${output}"
            assert_exec -w /workspaces/widgets c1 just pick
        done
    done
    container c1 '\\wsl.localhost\Ubuntu\home\me\widgets'
    captain exec --workspace //wsl.localhost/Ubuntu/home/me/widgets pick
    container c1 "/Users/me/It's [my] *widgets*"
    captain exec --workspace "/Users/me/It's [my] *widgets*" pick
}

@test "a similar folder is not a match" {
    container c1 'e:\dev\widgets'
    for path in /e/dev /e/dev/widgets2 /e/dev/widget /d/dev/widgets /dev/widgets '/e/dev/*' '/e/dev/widget?' /e/dev/widgets/sub /; do
        refused "no running dev container" captain exec --workspace "${path}" pick
        assert_output_contains 'name-of-c1 (running): e:\dev\widgets'
    done
    container c2 ""
    refused "no running dev container" captain exec --workspace / pick
    assert_no_exec
}

@test "a container without a folder in its label, or with a line break after it, is not a match" {
    # The label is empty, so what stands before it must not be taken for it.
    container c1 ""
    refused "no running dev container" captain exec --workspace /name-of-c1 pick
    assert_output_contains "name-of-c1 (running): "
    assert_output_lacks "(running): /name-of-c1"
    container c1 $'/e/dev/widgets\n' running /e/dev/widgets
    refused "no running dev container" captain exec --workspace /e/dev/widgets pick
    assert_no_exec
}

@test "the path of start is used unless --workspace names another, and exec doesn't change it" {
    container c1 'e:\dev\widgets'
    container c2 'e:\dev\other' running 'e:\dev\other' /workspaces/other
    rm "${RUNS}/captain-workspace"
    refused "--workspace" captain exec pick
    started
    captain exec --key "${KEY}" pick
    assert_exec -w /workspaces/widgets c1 just pick
    captain exec --workspace 'E:\dev\other' --key "${KEY}" pick
    assert_exec -w /workspaces/other c2 just pick
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
    rm "${HUB}/docker-calls"
    for text in "" relative $'/e/dev/widgets\nb' $'/e/dev/widgets\n' $'\n/e/dev/widgets'; do
        printf '%s\n' "${text}" > "${RUNS}/captain-workspace"
        refused "no usable path" captain exec --key "${KEY}" pick
    done
    for text in /e/dev/widgets $'/e/dev/widgets\nb'; do
        printf '%s' "${text}" > "${RUNS}/captain-workspace" # cut off
        refused "no usable path" captain exec --key "${KEY}" pick
    done
    echo /e/dev/widgets > elsewhere
    ln -sf "${PWD}/elsewhere" "${RUNS}/captain-workspace"
    refused "no usable path" captain exec --key "${KEY}" pick
    assert_no_docker
}

@test "a container that is not running is named, not used" {
    for state in exited created paused restarting; do
        container c1 'e:\dev\widgets' "${state}"
        refused "no running dev container" captain exec --workspace /e/dev/widgets pick
        assert_output_contains "name-of-c1 (${state}): e:\\dev\\widgets"
    done
    assert_no_exec
    # An old one next to the running one is no problem.
    container c2 'e:\dev\widgets'
    captain exec --workspace /e/dev/widgets pick
    assert_exec -w /workspaces/widgets c2 just pick
}

@test "two running matches are refused and listed" {
    container c1 'e:\dev\widgets'
    container c2 E:/dev/widgets/
    container c3 'e:\dev\other'
    refused "more than one" captain exec --workspace /e/dev/widgets pick
    assert_output_contains 'name-of-c1 (running): e:\dev\widgets'
    assert_output_contains 'name-of-c2 (running): E:/dev/widgets/'
    assert_output_lacks "name-of-c3"
    assert_no_exec
}

@test "what docker says about other containers is only shown, never evaluated or taken for another container" {
    container c1 $'e:\\dev\\x\nrunning\n/name-of-c9\ne:\\dev\\widgets'
    container c2 '$(touch pwned)`touch pwned`%s\n'
    container c3 $'e:\\dev\\\e[2Jwidgets\r'
    refused "no running dev container" captain exec --workspace /e/dev/widgets pick
    assert_output_contains '$(touch pwned)`touch pwned`%s\n'
    assert_output_lacks $'\e'
    assert_output_lacks $'\r'
    [ "$(grep -c '^  name-of-' <<<"${output}")" -eq 3 ] || fail "${output}"
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
    assert_no_exec
}

@test "no dev container, no docker, and a docker that fails are told apart" {
    refused "no running dev container" captain exec --workspace /e/dev/widgets pick
    assert_output_contains "none"
    echo 'Cannot connect to the Docker daemon' > "${HUB}/docker-fails"
    refused "Cannot connect to the Docker daemon" captain exec --workspace /e/dev/widgets pick
    assert_output_contains "could not list the containers"
    rm "${STUB_GH_DIR}/bin/docker"
    if command -v docker >/dev/null; then skip "a real docker is installed"; fi
    refused "docker not found" captain exec --workspace /e/dev/widgets pick
}

@test "a docker that hangs at any question about the container stops exec and herdr, and nothing runs there" {
    container c1 /e/dev/widgets
    container c2 /e/dev/other
    less_patience
    # <questions until then> <what it hangs at>
    while read -r count question; do
        docker_first "case \"\${all}\" in ${question}) echo \$\$ > '${HUB}/docker-pid'; exec sleep 300 ;; esac"
        for command in exec herdr; do
            rm -f "${HUB}/docker-calls" "${HUB}/docker-pid"
            refused "docker didn't answer within 1 seconds" timeout 60 bash "${CLONE}/scripts/captain.sh" "${command}" --workspace /e/dev/widgets pick
            assert_output_contains "ERROR: captain.sh: could not "
            # There is no other question after the first one without an answer.
            [ "$(wc -l < "${HUB}/docker-calls")" -eq "${count}" ] || fail "${question}:" "$(cat "${HUB}/docker-calls")"
            ! kill -0 "$(cat "${HUB}/docker-pid")" 2>/dev/null || fail "docker still runs"
            assert_no_exec
        done
    done <<'CASES'
1 "ps "*
2 *.State.Status*
4 *.Destination*
CASES
}

@test "a recipe may take longer than docker's answers" {
    container c1 /e/dev/widgets
    less_patience
    docker_first 'case "${all}" in exec*) sleep 3 ;; esac'
    echo "done at last" > "${HUB}/exec-out"
    echo 7 > "${HUB}/exec-status"
    for command in exec herdr; do
        run --separate-stderr captain "${command}" --workspace /e/dev/widgets pick
        [ "${status}" -eq 7 ] || fail "exit ${status}" "${stderr}"
        [ "${output}" = "done at last" ] || fail "${output}"
    done
}

@test "an answer about a container that is empty or not complete is an error" {
    container c1 /e/dev/widgets
    for answer in '' '\n' '.\n' 'running\n.\n' 'running\n/x\n' 'running\n/x\n/e/dev/widgets' 'running\n/x\n/e/dev/widgets\n' \
        'running\n/x\n/e/dev/widgets.' '\n/x\n/e/dev/widgets.\n' 'running\n\n/e/dev/widgets.\n'; do
        docker_first "case \"\${all}\" in *.State.Status*) printf '${answer}'; exit ;; esac"
        refused "could not read the state of container c1" captain exec --workspace /e/dev/widgets pick
        assert_no_exec
    done
    docker_first ""
    captain exec --workspace /e/dev/widgets pick
    assert_exec -w /workspaces/widgets c1 just pick
}

@test "refuses if the container's mounts don't show where the folder is" {
    container c1 'e:\dev\widgets' running 'e:\dev\elsewhere'
    refused "doesn't mount" captain exec --workspace /e/dev/widgets pick
    # A volume isn't the folder, even if its source looks like it.
    printf 'volume\te:\\dev\\widgets\t/workspaces\n' > "${HUB}/docker/c1/mounts"
    refused "doesn't mount" captain exec --workspace /e/dev/widgets pick
    printf 'bind\te:\\dev\\widgets\t/a\nbind\tE:/dev/widgets\t/b\n' > "${HUB}/docker/c1/mounts"
    refused "more than once" captain exec --workspace /e/dev/widgets pick
    assert_no_exec
}

@test "a mount's source may be the path inside Docker Desktop's virtual machine" {
    for source in /run/desktop/mnt/host/e/dev/Widgets /host_mnt/e/dev/Widgets /host_mnt/E/dev/widgets/; do
        container c1 'e:\dev\Widgets' running "${source}"
        captain exec --workspace 'E:\dev\widgets' pick || fail "${source}"
        assert_exec -w /workspaces/widgets c1 just pick
    done
    container c1 /Users/me/widgets running /host_mnt/Users/me/widgets
    captain exec --workspace /Users/me/widgets pick
    assert_exec -w /workspaces/widgets c1 just pick
    # A real folder with such a name
    container c1 /host_mnt/widgets
    captain exec --workspace /host_mnt/widgets pick
    assert_exec -w /workspaces/widgets c1 just pick
    for source in /run/desktop/mnt/host/d/dev/widgets /srv/host_mnt/e/dev/widgets /host_mnt/e/dev/widgets/sub; do
        container c1 'e:\dev\widgets' running "${source}"
        refused "doesn't mount" captain exec --workspace /e/dev/widgets pick
    done
    assert_no_exec
}

@test "exec changes nothing in the clone and doesn't update it" {
    container c1 /e/dev/widgets
    before="$(git -C "${CLONE}" rev-parse HEAD)"
    config true human
    push_main "newer"
    captain exec --workspace /e/dev/widgets pick
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "${before}" ]
    [ "$(ls -A "${RUNS}")" = "captain-clone
captain-workspace
main" ] || fail "$(ls -A "${RUNS}")"
}

# --- check-pr: the conditions for a merge --------------------------------------------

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

@test "check-pr passes for an agent's approved task, and prints author, method and gate changes" {
    project
    task_pr
    refs="$(git -C "${HUB}/widgets.git" for-each-ref)"
    mergeable
    [ "${output}" = "PR #5 (task/t-1-do-it) may be merged at ${SHA}.
Author: agents
Merge method: merge
Gate changes: none" ] || fail "${output}"
    [ -z "${stderr}" ] || fail "${stderr}"
    [ "$(git -C "${HUB}/widgets.git" for-each-ref)" = "${refs}" ]
    [ "$(git -C "${CLONE}" symbolic-ref HEAD)" = refs/heads/main ]
    [ -z "$(git -C "${CLONE}" status --porcelain)" ]
    [ "$(grep -c '^pr view' "${CALLS}")" -eq 1 ] || fail "the PR was read more than once"
}

@test "check-pr refuses unusable arguments before anything is called" {
    project
    task_pr
    : > "${CALLS}"
    before="$(git -C "${CLONE}" rev-parse HEAD)"
    in_seed checkout -q main
    echo x > "${SEED}/src/new"
    push_main "newer"
    for pr in "" 0 05 5x '#5' -5 5/files 12345678901 https://github.com/acme/widgets/pull/5; do
        refused "ERROR: captain.sh: " captain check-pr "${pr}" "${SHA}" --key "${KEY}"
    done
    for sha in "" "${SHA:0:39}" "${SHA}0" "${SHA:0:12}" main "${SHA:0:39}g" "${SHA:0:39}A"; do
        refused "40 characters" captain check-pr 5 "${sha}" --key "${KEY}"
    done
    refused "one PR and one commit" captain check-pr 5 "${SHA}" 6 --key "${KEY}"
    refused "needs --key" captain check-pr 5 "${SHA}"
    refused "needs a value" captain check-pr 5 "${SHA}" --key
    refused "needs a value" check_pr --reviewer
    refused "needs a name" check_pr --reviewer " "
    refused "one line" check_pr --reviewer $'a\nb'
    refused "unknown option: --force" check_pr --force
    refused "unknown option: --kex" captain check-pr 5 "${SHA}" "--kex=${KEY}"
    assert_output_lacks "${KEY}"
    assert_no_gh
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "${before}" ]
}

@test "check-pr brings the clone up to date first, and stops if that changes the script" {
    project
    task_pr
    in_seed checkout -q main
    echo '# newer' >> "${SEED}/scripts/captain.sh"
    push_main "a newer script"
    : > "${CALLS}"
    unreadable "changed captain.sh itself"
    assert_no_gh
    if git -C "${CLONE}" cat-file -e "${SHA}" 2>/dev/null; then fail "the PR was fetched"; fi
}

@test "condition run: a wrong key, a run that is over, a damaged record and no run" {
    project
    task_pr
    : > "${CALLS}"
    right="${KEY}"
    KEY=0123456789abcdef0123456789abcdef
    not_mergeable run "doesn't belong to the active run"
    KEY="${right}"
    now_is "$(($(date +%s) + 7200))"
    sed -i "s/^ends=.*/ends=$(($(cat "${HUB}/now") - 1))/" "${RECORD}"
    not_mergeable run "time limit"
    echo x >> "${RECORD}"
    not_mergeable run "damaged"
    mv "${RECORD}" "${BATS_TEST_TMPDIR}/record"
    not_mergeable run "no active run"
    assert_no_gh
}

@test "conditions project, login and approval rule are those of a start" {
    project
    task_pr
    echo '{"viewerPermission":"WRITE"}' > "${HUB}/repo.json"
    not_mergeable login "WRITE"
    echo '{"viewerPermission":"ADMIN"}' > "${HUB}/repo.json"
    "${REAL_JQ}" .rules "${REPO_ROOT}/.github/rulesets/main.json" > "${HUB}/rules.json"
    not_mergeable "approval rule" "requires an approval"
    in_seed checkout -q main
    config false approval
    push_main "no Captain any more"
    not_mergeable project "captain.allowed is false"
    config true human
    push_main "another gate"
    not_mergeable project "github.merge_gate is human"
}

@test "conditions of the PR itself: state, draft, base, fork, branch, head and mergeable" {
    project
    task_pr
    cp "${HUB}/pr.json" "${HUB}/good.json"
    while IFS='|' read -r change condition text; do
        cp "${HUB}/good.json" "${HUB}/pr.json"
        pr_is "${change}"
        not_mergeable "${condition}" "${text}" --reviewer codex
    done <<'CASES'
.state = "MERGED"|state|MERGED
.state = "CLOSED"|state|CLOSED
.isDraft = true|draft|draft
.baseRefName = "release"|base|release
.isCrossRepository = true|fork|fork
.headRefName = "dependabot/npm/x"|branch|dependabot/npm/x
.headRefName = "main"|branch|main
.headRefName = "task/"|branch|task/
.headRefName = "x/task/t-1-a"|branch|x/task/t-1-a
.headRefOid = "0123456789012345678901234567890123456789"|head|0123456789012345678901234567890123456789
.mergeable = "CONFLICTING"|mergeable|CONFLICTING
.mergeable = "UNKNOWN"|mergeable|Run this again
.mergeable = "NEW"|mergeable|NEW
CASES
}

@test "a push between GitHub's answer and the fetch is caught" {
    project
    task_pr
    echo three > "${SEED}/src/a.txt"
    in_seed commit -qam "pushed later"
    in_seed push -q "${HUB}/widgets.git" HEAD:refs/pull/5/head
    not_mergeable head "$(in_seed rev-parse HEAD)"
}

@test "an answer about the PR that can't be read stops with exit code 1" {
    project
    task_pr
    cp "${HUB}/pr.json" "${HUB}/good.json"
    for change in 'del(.headRefOid)' '.headRefOid = "abc"' '.isDraft = null' '.isCrossRepository = null' '.author = null' \
        '.headRefName = null' '.mergeable = null' '.state = ""' '.headRefName = "task/t-1-a\nmore"' '{}'; do
        cp "${HUB}/good.json" "${HUB}/pr.json"
        pr_is "${change}"
        unreadable "GitHub's answer about PR #5"
    done
    echo 'oops' > "${HUB}/pr.json"
    unreadable "could not read PR #5"
    cp "${HUB}/good.json" "${HUB}/pr.json"
    echo '{}' > "${HUB}/user.json"
    unreadable "your gh login"
    echo '{"login":"human"}' > "${HUB}/user.json"
    git -C "${HUB}/widgets.git" update-ref -d refs/pull/5/head
    unreadable "could not fetch PR #5"
}

# The list of spec 0004 §4.5, with a file in each folder. The names that count in every folder are here twice.
PROTECTED=".agenticwork.json
.devcontainer.json
.devcontainer/post-create.sh
.github/rulesets/main.json
.github/workflows/ci.yml
base-image/guards/hook.sh
scripts/captain.sh
scripts/render-guards.sh
scripts/setup-github.sh
.agents/guards.json
.agents/hooks.json
.agents/skills/captain/SKILL.md
.agents/skills/x/CLAUDE.md
.agents/skills/x/.agents/y
.agents/skills/x/.claude/settings.json
.agents/skills/x/.mcp.json"
for name in AGENTS.md AGENTS.override.md CLAUDE.md CLAUDE.local.md GEMINI.md .mcp.json \
    .claude/settings.json .codex/config.toml .gemini/settings.json .agents/rules/x.md .agent/x _agents/x _agent/x; do
    PROTECTED+=$'\n'"${name}"$'\n'"sub/dir/${name}"
done
PROTECTED+=$'\n'"sub/.agents/skills/x/SKILL.md"
PROTECTED="$(LC_ALL=C sort <<<"${PROTECTED}")"

# protected_project: a main that has all of them
protected_project() {
    local path
    while IFS= read -r path; do
        mkdir -p "${SEED}/$(dirname "${path}")"
        [ -e "${SEED}/${path}" ] || printf 'one\ntwo\nthree\n%s\n' "${path}" > "${SEED}/${path}"
    done <<<"${PROTECTED}"
    project
}

# protected_are <file>...: check-pr refuses the PR and names exactly these files, in any order
protected_are() {
    local want
    want="$(printf '  %s\n' "$@" | LC_ALL=C sort)"
    not_mergeable "protected files" "so the human merges it" --reviewer codex
    [ "$(grep '^  ' <<<"${stderr}")" = "${want}" ] || fail "expected:" "${want}" "--- got:" "${stderr}"
}

# add <file>...: write new files on the seed's branch
add() {
    local path
    for path in "$@"; do
        mkdir -p "$(dirname "${SEED}/${path}")"
        echo x > "${SEED}/${path}"
    done
}

@test "each protected path is refused if it is changed" {
    protected_project
    mapfile -t paths <<<"${PROTECTED}"
    branch plan/x
    for path in "${paths[@]}"; do echo more >> "${SEED}/${path}"; done
    open_pr
    protected_are "${paths[@]}"
}

@test "each protected path is refused if it is deleted" {
    protected_project
    mapfile -t paths <<<"${PROTECTED}"
    branch plan/x
    in_seed rm -q -- "${paths[@]}"
    open_pr
    protected_are "${paths[@]}"
}

@test "each protected path is refused if it is renamed, under the old and the new path" {
    protected_project
    mapfile -t paths <<<"${PROTECTED}"
    branch plan/x
    for i in "${!paths[@]}"; do in_seed mv -- "${paths[i]}" "src/elsewhere-${i}"; done
    open_pr
    protected_are "${paths[@]}"
    in_seed mv src/a.txt src/CLAUDE.md
    open_pr
    protected_are "${paths[@]}" src/CLAUDE.md
}

@test "a single protected file is enough" {
    project
    for path in sub/CLAUDE.md .codex/config.toml .devcontainer.json .agents/skills/x/_agent/y; do
        branch plan/x
        add "${path}"
        open_pr
        protected_are "${path}"
    done
}

@test "a protected path is refused in other upper and lower case, and with an odd name" {
    protected_project
    branch plan/x
    paths=(agents.MD .GitHub/Workflows/new.yml Scripts/Captain.sh ".github/workflows/with space.yml" docs/claude.md
        .agents/skills/CAPTAIN/x .Agents/skills/x/SKILL.md .agents/SKILLS/x/SKILL.md .agents/skills/x/.Claude/y
        -x/AGENTS.md $'\xc3\xbc "q"/GEMINI.md' 'a\b/.mcp.json' '*/.codex/[x]' '.claude/a\b "c" $(d) `e`')
    add "${paths[@]}" $'.github/workflows/a\nb "\xc3\xbc".yml' $'a\nb/CLAUDE.md' $'.gemini/\t'
    open_pr
    protected_are "${paths[@]}" $'.github/workflows/a?b "\xc3\xbc".yml' 'a?b/CLAUDE.md' '.gemini/?'
}

@test "a link or a file in the place of a protected folder, or of a folder above a protected path, is refused" {
    project
    for path in .claude sub/.codex .agents .agents/skills .agents/skills/x .agents/skills/captain .github base-image .devcontainer; do
        branch plan/x
        in_seed clean -qfd
        mkdir -p "$(dirname "${SEED}/${path}")"
        ln -s src "${SEED}/${path}"
        open_pr
        protected_are "${path}"
    done
}

@test "a submodule in the place of a skill is refused, also if .gitmodules asks to ignore it" {
    project
    branch plan/x
    printf '[submodule "x"]\n\tpath = .agents/skills/x\n\turl = ./x\n\tignore = all\n' > "${SEED}/.gitmodules"
    in_seed add .gitmodules
    in_seed update-index --add --cacheinfo "160000,$(in_seed rev-parse main),.agents/skills/x"
    in_seed commit -qm "submodule"
    mkdir -p "${SEED}/.agents/skills/x"
    open_pr
    protected_are .agents/skills/x
}

@test "names that only look like a protected path are fine, and so are the project's own skills" {
    project
    branch plan/x
    skills=(.agents/skills/captain-x/SKILL.md .agents/skills/work-task/SKILL.md .agents/skills/work-task/captain/x .agents/skills/x/scripts/captain.sh)
    add docs/CLAUDE.md.txt docs/my-CLAUDE.md src/claude/x src/agents/x AGENTS.md.txt .github/workflows-old/x scripts/captain.shx \
        docs/scripts/captain.sh docs/.agenticwork.json sub/.devcontainer/x .claude-old/x .mcp.json.bak/x _agents_/x \
        $'AGENTS.md\nx' $'x\nAGENTS.md' ' AGENTS.md' 'CLAUDE.md\x' '"CLAUDE.md"' $'\xc3\xbcCLAUDE.md' "${skills[@]}"
    open_pr
    mergeable --reviewer codex
    # A skill is still a gate change.
    want="$(printf '  %s\n' .github/workflows-old/x scripts/captain.shx "${skills[@]}" | LC_ALL=C sort)"
    [ "${output#*Gate changes:$'\n'}" = "${want}" ] || fail "${output}"
}

@test "if the changed files can't be compared with the lists, check-pr stops with exit code 1" {
    project
    task_pr
    printf '#!/bin/sh\ncase "${WANTED+x}" in x) exit 2 ;; esac\nexec %s "$@"\n' "$(command -v awk)" > "${STUB_GH_DIR}/bin/awk"
    chmod +x "${STUB_GH_DIR}/bin/awk"
    unreadable "could not search the changed files"
}

@test "a protected file is found behind more than 100 others" {
    project
    branch plan/x
    mkdir "${SEED}/many"
    for i in {1..350}; do echo "${i}" > "${SEED}/many/${i}"; done
    open_pr
    mergeable --reviewer codex
    echo x > "${SEED}/scripts/setup-github.sh"
    open_pr
    not_mergeable "protected files" "scripts/setup-github.sh" --reviewer codex
}

@test "what main changed since the branch left it is not the PR's change" {
    project
    task_pr
    in_seed checkout -q main
    echo rules > "${SEED}/AGENTS.md"
    push_main "the human changed the rules"
    green_on "$(in_seed rev-parse main)"
    mergeable
}

@test "with several commits where the branch left main, a protected change can't hide behind one of them" {
    echo old > "${SEED}/AGENTS.md"
    project
    in_seed checkout -q -b side
    echo side > "${SEED}/src/side.txt"
    in_seed add -A
    in_seed commit -qm "side"
    in_seed checkout -q main
    echo new > "${SEED}/AGENTS.md"
    in_seed commit -qam "new rules"
    in_seed branch rules
    in_seed merge -q --no-ff -m "main merges side" side
    in_seed push -q "${HUB}/widgets.git" main
    green_on "$(in_seed rev-parse main)"
    # The branch merges the same two commits, but keeps the old rules.
    for order in "rules side" "side rules"; do
        in_seed checkout -q -f -B plan/x "${order% *}"
        in_seed merge -q --no-commit --no-ff "${order#* }"
        echo old > "${SEED}/AGENTS.md"
        open_pr
        [ "$(in_seed merge-base --all main HEAD | wc -l)" -eq 2 ]
        not_mergeable "protected files" "AGENTS.md" --reviewer codex
    done
}

@test "a shallow clone is refused" {
    project
    task_pr
    git -C "${CLONE}" rev-parse HEAD > "${CLONE}/.git/shallow"
    unreadable "shallow clone"
}

@test "nothing of the branch runs, and its attributes don't count" {
    project
    pwned="${BATS_TEST_TMPDIR}/pwned"
    for name in diff.evil.command diff.evil.textconv filter.evil.smudge filter.evil.clean merge.evil.driver diff.external; do
        git -C "${CLONE}" config "${name}" "touch ${pwned}; cat"
    done
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    printf '* diff=evil filter=evil merge=evil\n' > "${SEED}/.gitattributes"
    mkdir -p "${SEED}/.githooks"
    printf '#!/bin/sh\ntouch "%s"\n' "${pwned}" > "${SEED}/.githooks/post-checkout"
    open_pr
    mergeable
    assert_output_contains "  .githooks/post-checkout"
    [ ! -e "${pwned}" ] || fail "a program ran"
    [ ! -e "${CLONE}/.gitattributes" ] || fail "the branch was checked out"
}

@test "condition human task: completing one is refused on every kind of branch, also if it moves" {
    project
    for name in plan/x fix/x task/h-1-x; do
        branch "${name}"
        task sub/h-1.md h-1 completed human approved
        open_pr
        not_mergeable "human task" "h-1 (tasks/sub/h-1.md)" --reviewer codex
    done
    # Without the tag, moved, and next to an approved task
    branch task/t-1-x
    task t-1.md t-1 completed approved
    in_seed rm -q tasks/sub/h-1.md
    task $'other/m\xc3\xb6ved "it".md' h-1 completed approved
    open_pr
    not_mergeable "human task" $'h-1 (tasks/other/m\xc3\xb6ved "it".md)' --reviewer codex
    # With another id in the same file
    branch plan/x
    task sub/h-1.md t-77 completed approved
    open_pr
    not_mergeable "human task" "t-77 (tasks/sub/h-1.md)" --reviewer codex
}

@test "a human task may change without being completed, or be completed on main already" {
    project
    branch plan/x
    task sub/h-1.md h-1 blocked human y
    open_pr
    mergeable --reviewer codex
    in_seed checkout -q main
    task sub/h-1.md h-1 completed human
    push_main "the human completed it"
    green_on "$(in_seed rev-parse main)"
    branch plan/x
    task sub/h-1.md h-1 completed human y
    open_pr
    mergeable --reviewer codex
}

@test "a changed task whose id or status can't be read stops with exit code 1" {
    project
    for text in 'id: h-1\nstatus: done' '"id": h-1\nstatus: completed' 'id: h-1\n"status": completed' 'title: x'; do
        branch plan/x
        printf -- '---\n%b\n---\n' "${text}" > "${SEED}/tasks/sub/h-1.md"
        open_pr
        unreadable "can't tell the id and status" --reviewer codex
    done
}

@test "condition review: a task must be completed and approved at the commit" {
    project
    for state in "in-review approved" "completed x" "pending x"; do
        branch task/t-1-do-it
        # shellcheck disable=SC2086 # status and tag
        task t-1.md t-1 ${state}
        open_pr
        not_mergeable review "task t-1" --reviewer codex
    done
    branch task/t-1-do-it
    in_seed rm -q tasks/t-1.md
    open_pr
    not_mergeable review "missing" --reviewer codex
}

@test "a task branch belongs to the task of main with the longest matching id" {
    project
    branch task/t-1-b-do-it
    task t-1.md t-1 completed approved
    open_pr
    not_mergeable review "task t-1-b is pending"
    # Removing the longer one doesn't hand the branch to the other.
    in_seed rm -q tasks/t-1-b.md
    open_pr
    not_mergeable review "task t-1-b is missing"
    for name in task/t-2-x task/t task/-x; do
        branch "${name}"
        task t-1.md t-1 completed approved
        open_pr
        not_mergeable review "main has no task"
    done
}

@test "a task id that exists twice stops with exit code 1" {
    project
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    task copy.md t-1 completed approved
    open_pr
    unreadable "more than one task t-1"
}

@test "a task that main has as completed needs a reviewer: its approval was for an earlier PR" {
    project
    branch task/t-9-again
    echo two > "${SEED}/src/a.txt"
    open_pr
    not_mergeable review "completed on main already"
    mergeable --reviewer codex
}

@test "plan and fix branches, and every PR by the login's own account, need --reviewer" {
    project
    for name in plan/x fix/x; do
        branch "${name}"
        open_pr
        not_mergeable review "--reviewer"
        mergeable --reviewer codex
    done
    task_pr
    pr_is '.author.login = "Human"'
    not_mergeable review "your own account"
    mergeable --reviewer "codex 5"
    assert_output_contains "Author: Human (your own account)"
}

@test "condition checks: only success of every required check is green" {
    project
    task_pr
    for state in failure cancelled timed_out skipped neutral action_required stale queued in_progress; do
        { run_of "${FIRST}"; run_of "${SECOND}" "${state}"; } | runs_on "${SHA}"
        not_mergeable checks "${SECOND}"
        assert_output_lacks "${FIRST}"
    done
}

@test "a missing check is not green, whatever similar names there are" {
    project
    task_pr
    run_of other | runs_on "${SHA}"
    not_mergeable checks "\"${FIRST}\": missing"
    { run_of "${FIRST}"; run_of "${SECOND} "; run_of "${SECOND}\\"; run_of "x ${SECOND}"; } | runs_on "${SHA}"
    not_mergeable checks "\"${SECOND}\": missing"
    # Green on main only
    runs_on "${SHA}" < /dev/null
    not_mergeable checks "missing"
}

@test "a check of the right name by another app, or a commit status, doesn't count" {
    project
    task_pr
    { run_of "${FIRST}"; run_of "${SECOND}" success 2026-01-01T10:00:00Z 999; } | runs_on "${SHA}"
    "${REAL_JQ}" -n --arg c "${SECOND}" '{statuses: [{id: 1, state: "success", context: $c, updated_at: "2026-01-01T10:00:00Z"}]}' > "${HUB}/${SHA}-status.json"
    not_mergeable checks "\"${SECOND}\": missing"
    # And one that failed doesn't stop the right one.
    { all_green; run_of "${SECOND}" failure 2026-01-01T11:00:00Z 999; } | runs_on "${SHA}"
    mergeable
}

# ext_status <state> <commit>: a commit status of the check `ext`
ext_status() {
    "${REAL_JQ}" -n --arg s "$1" '{statuses: [{id: 1, state: $s, context: "ext", updated_at: "2026-01-01T10:00:00Z"}]}' > "${HUB}/$2-status.json"
}

@test "a required check of any app: each app's latest result and commit statuses count" {
    project
    task_pr
    "${REAL_JQ}" 'map(if .type == "required_status_checks" then .parameters.required_status_checks = [{context: "ext"}] else . end)' "${HUB}/rules.json" > "${HUB}/ext.json"
    cp "${HUB}/ext.json" "${HUB}/rules.json"
    not_mergeable checks '"ext": missing'
    ext_status success "${SHA}"
    mergeable
    for state in pending failure error; do
        ext_status "${state}" "${SHA}"
        not_mergeable checks '"ext"'
    done
    run_of ext failure 2026-01-01T09:00:00Z 7 | runs_on "${SHA}"
    ext_status success "${SHA}"
    not_mergeable checks '"ext": failed'
    runs_on "${SHA}" < /dev/null
    ext_status success "${SHA}"
    ext_status failure "$(in_seed rev-parse main)"
    not_mergeable main '"ext"'
}

@test "only the latest run of a check counts, whatever its place and page" {
    project
    task_pr
    early=2026-01-01T09:00:00Z same=2026-01-01T10:00:00Z late=2026-01-01T11:00:00Z
    # Rerun to green
    { run_of "${SECOND}" failure "${early}"; all_green; } | runs_on "${SHA}"
    mergeable
    { all_green; run_of "${SECOND}" failure "${early}"; } | runs_on "${SHA}"
    mergeable
    # Rerun to red, still running, still queued
    for rerun in "failure ${late}" "in_progress ${late}" "queued -"; do
        # shellcheck disable=SC2086 # state and start
        { run_of "${SECOND}" ${rerun}; all_green; } | runs_on "${SHA}"
        not_mergeable checks "${SECOND}"
    done
    # With the same start, the higher id is the later one.
    { run_of "${FIRST}"; run_of "${SECOND}" failure "${same}" 15368 10; run_of "${SECOND}" success "${same}" 15368 9; } | runs_on "${SHA}"
    not_mergeable checks "${SECOND}"
    # The later result is on the second page.
    all_green | runs_on "${SHA}"
    run_of "${SECOND}" failure "${late}" | "${REAL_JQ}" -sc '{check_runs: .}' >> "${HUB}/${SHA}-check-runs.json"
    not_mergeable checks "${SECOND}"
    # A page that can't be read is no answer.
    all_green | runs_on "${SHA}"
    echo '{"message":"oops"}' >> "${HUB}/${SHA}-check-runs.json"
    unreadable "could not read the checks"
}

@test "an empty list of required checks is refused, and one on a later page counts" {
    project
    task_pr
    cp "${HUB}/rules.json" "${HUB}/all.json"
    "${REAL_JQ}" 'map(select(.type != "required_status_checks"))' "${HUB}/all.json" > "${HUB}/rules.json"
    not_mergeable checks "require no checks"
    "${REAL_JQ}" 'map(if .type == "required_status_checks" then .parameters.required_status_checks = [] else . end)' "${HUB}/all.json" > "${HUB}/rules.json"
    not_mergeable checks "require no checks"
    cp "${HUB}/all.json" "${HUB}/rules.json"
    echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"page two","integration_id":15368}]}}]' >> "${HUB}/rules.json"
    not_mergeable checks '"page two": missing'
}

@test "condition main: a failed required check there is refused, and --repairs-main skips only that" {
    project
    task_pr
    main="$(in_seed rev-parse main)"
    { all_green; run_of "${SECOND}" failure 2026-01-01T11:00:00Z; } | runs_on "${main}"
    not_mergeable main "${SECOND}"
    mergeable --repairs-main
    run_of "${SECOND}" failure | runs_on "${SHA}"
    not_mergeable checks "${SECOND}" --repairs-main
    green_on "${SHA}"
    pr_is '.isDraft = true'
    not_mergeable draft "draft" --repairs-main
    pr_is '.isDraft = false | .author.login = "human"'
    not_mergeable review "--reviewer" --repairs-main
    pr_is '.author.login = "agents"'
    # Rerun to green, and a failed check that nobody requires
    { run_of "${SECOND}" failure 2026-01-01T09:00:00Z; all_green; run_of other failure; } | runs_on "${main}"
    mergeable
    [ -z "${stderr}" ] || fail "${stderr}"
}

@test "a check that is running or missing on main doesn't stop the merge, but isn't shown as green" {
    project
    task_pr
    main="$(in_seed rev-parse main)"
    run_of "${FIRST}" in_progress | runs_on "${main}"
    mergeable
    output="${stderr}"
    assert_output_contains "WARNING: not every required check is green on main"
    assert_output_contains "\"${FIRST}\": pending"
    assert_output_contains "\"${SECOND}\": missing"
    echo '{}' > "${HUB}/${main}-check-runs.json"
    unreadable "could not read the checks of ${main}"
    mergeable --repairs-main
}

@test "the merge method is the first that every rule and the repository allow" {
    project
    task_pr
    cp "${HUB}/rules.json" "${HUB}/all.json"
    while IFS='|' read -r rules merge squash rebase method; do
        "${REAL_JQ}" "${rules}" "${HUB}/all.json" > "${HUB}/rules.json"
        echo "{\"viewerPermission\":\"ADMIN\",\"mergeCommitAllowed\":${merge},\"squashMergeAllowed\":${squash},\"rebaseMergeAllowed\":${rebase}}" > "${HUB}/repo.json"
        if [ -z "${method}" ]; then not_mergeable "merge method" "no merge method"; continue; fi
        mergeable
        assert_output_contains "Merge method: ${method}"
    done <<'CASES'
.|true|true|true|merge
.|false|true|true|squash
.|false|false|true|rebase
.|false|false|false|
. + [{"type":"required_linear_history"}]|true|true|true|squash
. + [{"type":"pull_request","parameters":{"allowed_merge_methods":["rebase"]}}]|true|true|true|rebase
. + [{"type":"pull_request","parameters":{"allowed_merge_methods":["rebase"]}}]|true|true|false|
. + [{"type":"pull_request","parameters":{"allowed_merge_methods":[]}}]|true|true|true|
map(del(.parameters.allowed_merge_methods))|true|true|true|merge
CASES
    cp "${HUB}/all.json" "${HUB}/rules.json"
    echo '{"viewerPermission":"ADMIN"}' > "${HUB}/repo.json"
    unreadable "which merge methods"
}

@test "gate changes: the built-in paths and those of the project's main, with their names as they are" {
    project 'deploy/' $'gr\xc3\xb6\xc3\x9fe [x]*' 'a, b]'
    branch task/t-1-do-it
    task t-1.md t-1 completed approved
    mkdir -p "${SEED}/tests" "${SEED}/deploy" "${SEED}/a, b]" "${SEED}/deployment"
    touch "${SEED}/Justfile" "${SEED}/tests/x y.bats" "${SEED}/deploy/run" "${SEED}/deployment/no" \
        "${SEED}/a, b]/c" "${SEED}/"$'gr\xc3\xb6\xc3\x9fe [x]*' "${SEED}/"$'gr\xc3\xb6\xc3\x9fe xx'
    open_pr
    mergeable
    [ "${output#*Merge method: merge}" = $'\nGate changes:\n  Justfile\n  a, b]/c\n  deploy/run\n  gr\xc3\xb6\xc3\x9fe [x]*\n  tests/x y.bats' ] || fail "${output}"
}

# gate_paths_on_main <JSON members of pr>: main gets these settings
gate_paths_on_main() {
    in_seed checkout -q -f main
    printf '{"version": 1, "pr": {%s},\n "github": {"merge_gate": "approval"}, "captain": {"allowed": true}}\n' "$1" > "${SEED}/.agenticwork.json"
    push_main "gate paths: $1"
    green_on "$(in_seed rev-parse main)"
}

@test "pr.gate_paths that can't be read safely stop with exit code 1" {
    project
    task_pr
    while IFS= read -r paths; do
        gate_paths_on_main "${paths}"
        unreadable ".agenticwork.json on main"
    done <<'LINES'
"gate_paths": ["a\"b"]
"gate_paths": ["d\u0065ploy"]
"gate_p\u0061ths": ["deploy"]
"gate_paths": "deploy"
"gate_paths": ["a", 1]
"gate_paths": ["a" "b"]
"gate_paths": ["a",]
"gate_paths": ["a"
"gate_paths": null
"gate_paths": [["a"]]
"gate_paths": ["a"], "gate_paths": []
"gate_paths": [""]
"gate_paths": ["/a"]
"gate_paths": ["a/../b"]
"gate_paths": ["./a"]
"gate_paths": ["a//"]
LINES
}

@test "pr.gate_paths may be missing, empty, spread over lines or contain its own name" {
    project
    task_pr
    for paths in '' '"gate_paths": []' '"gate_paths": [ ]' $'"gate_paths":\n[\n"src",\n  "x"\n]' '"gate_paths": ["gate_paths", "src/a.txt"]'; do
        gate_paths_on_main "${paths}"
        mergeable
        case "${paths}" in
            *src*) assert_output_contains "  src/a.txt" ;;
            *) assert_output_contains "Gate changes: none" ;;
        esac
    done
}

@test "a failing gh stops check-pr with exit code 1, whichever call it is" {
    project
    task_pr
    mv "${STUB_GH_DIR}/bin/gh" "${STUB_GH_DIR}/bin/gh-works"
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
n="$(($(cat "${HUB}/count") + 1))"
echo "${n}" > "${HUB}/count"
"${0}-works" "$@" || exit
[ "${n}" -ne "$(cat "${HUB}/fail-at")" ] || { echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; } # like a request that fails after the first page
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
    echo 0 > "${HUB}/fail-at"
    echo 0 > "${HUB}/count"
    mergeable
    calls="$(cat "${HUB}/count")"
    [ "${calls}" -ge 9 ] || fail "only ${calls} calls"
    for ((i = 1; i <= calls; i++)); do
        echo "${i}" > "${HUB}/fail-at"
        echo 0 > "${HUB}/count"
        unreadable "could not read"
        assert_output_contains "gh: Bad Gateway (HTTP 502)"
        [ "$(cat "${HUB}/count")" -eq "${i}" ] || fail "it went on after call ${i} had failed"
    done
}

@test "every protected file is a gate change in captain.sh" {
    # check-pr refuses such a PR before it lists gate changes, so this runs the functions themselves.
    # shellcheck source=/dev/null
    . <(sed -n '/^NEWLINE=/p; /^\(PROTECTED_PATHS\|GATE_PATHS\|AGENT_FILES\)="/,/"$/p
        /^\(matching_files\|require_unprotected\|find_gate_changes\)() {$/,/^}$/p' "${REPO_ROOT}/scripts/captain.sh")
    refuse() { REFUSED="$2"; }
    project_gate_paths() { :; }
    indented() { sed 's/^/  /'; }
    die() { fail "$*"; }
    # The files come from the lists themselves, so a new entry is covered at once.
    CHANGED="$(while IFS= read -r entry; do printf '%s\n' "${entry}/x" "${entry^^}"; done <<<"${PROTECTED_PATHS}"
        while IFS= read -r entry; do printf '%s\n' "${entry}/x" "sub/${entry}" "sub/dir/${entry^^}/y"; done <<<"${AGENT_FILES}")"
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
    printf '%s' '**A Captain wrote this review, not the human whose account it is shown under.** A Captain is a host assistant that the human has asked to work through approved specs (ADR-0015).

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


# --- bash 3.2 ------------------------------------------------------------------------

# newer_bash <file>: print the lines that bash 3.2, the bash of macOS, can't run. CI has only a newer one.
# This finds the usual constructs, not everything. A list of its own may be empty, which is an error there with
# `set -u`, so arrays aren't used at all.
newer_bash() {
    grep -nE \
        -e '(^|[^[:alnum:]_])(mapfile|readarray|coproc)([^[:alnum:]_]|$)' \
        -e '(declare|local|typeset|readonly)[[:space:]]+-[[:alpha:]]*[aAnglu]' \
        -e '\$\{[!#]?[[:alnum:]_]+\[[@*]\]' \
        -e '[[:alnum:]_]=\(([^(]|$)' \
        -e '\$\{[[:alnum:]_@*]+(,|\^|@[[:alpha:]]\})' \
        -e '&>>|\|&|;;&|;&' \
        -e '%\([^)]*\)T' \
        -e '(\[\[|\[|test)[[:space:]]+(-v|-R)[[:space:]]' \
        -e 'wait[[:space:]]+-n|shopt|BASHPID|EPOCH(SECONDS|REALTIME)|\{[[:alnum:]_]+\}[<>]' "$1"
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
LINES
    run newer_bash "${REPO_ROOT}/scripts/captain.sh"
    [ "${status}" -eq 1 ] || fail "${output}"
}
