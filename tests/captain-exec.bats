#!/usr/bin/env bats
# scripts/captain.sh exec and herdr: what a host Captain runs in the container (spec 0004 §4.6; ADR-0015)

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
}

assert_no_exec() { [ ! -e "${HUB}/exec-args" ] || fail "docker exec was called:" "$(tr '\0' '\n' < "${HUB}/exec-args")"; }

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
