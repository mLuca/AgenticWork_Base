#!/usr/bin/env bats
# scripts/captain.sh register: the place of the Captain's clone (spec 0004 §4.6; ADR-0015)

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
}

# --- register: the place of the clone ----------------------------------------------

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
