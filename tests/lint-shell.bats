#!/usr/bin/env bats
# `just lint-shell` (tpl-048): shellcheck runs on every tracked *.sh, *.bash, Git hook and *.bats file.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    git_init .
    mkdir -p .githooks tests
    printf '#!/usr/bin/env bash\necho hook\n' > .githooks/pre-push
    printf '#!/usr/bin/env bash\necho script\n' > good.sh
    printf 'helper() { echo helper; }\n' | bash_file tests/helper.bash
    bats_file tests/good.bats 'grep -q x f'
    git add -A
}

lint() {
    just --justfile "${REPO_ROOT}/justfile" --working-directory "${PWD}" lint-shell
}

# bash_file <path>: stdin as a sourced file, which names its shell in a directive instead of a shebang
bash_file() { { printf '# shellcheck shell=bash\n'; cat; } > "$1"; }

# bats_file <path> <line>...: a bats file with one test that has these lines
bats_file() {
    local path="$1"
    shift
    { printf '#!/usr/bin/env bats\n\n@%s "a test" {\n' test; printf '    %s\n' "$@"; printf '}\n'; } > "${path}"
}

@test "clean files pass, and every kind is listed" {
    run lint
    [ "${status}" -eq 0 ] || fail "${output}"
    for file in good.sh tests/helper.bash .githooks/pre-push tests/good.bats; do
        assert_output_contains "    ${file}"
    done
}

@test "a bare '! grep' before the last command of a bats test fails" {
    bats_file tests/bad.bats '! grep -q x f' 'true'
    git add -A
    run lint
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "tests/bad.bats"
    assert_output_contains "SC2314"
}

@test "SC2016, SC2030 and SC2031 are accepted in bats files only" {
    # shellcheck disable=SC2016 # literal shell code
    literal='echo '"'"'$HOME'"'"
    # shellcheck disable=SC2016 # literal shell code
    subshell=('n=1' '(n=2; echo "${n}")' 'echo "${n}"')
    bats_file tests/codes.bats "${literal}" "${subshell[@]}"
    git add -A
    run lint
    [ "${status}" -eq 0 ] || fail "${output}"

    printf '%s\n' "${literal}" "${subshell[@]}" | bash_file tests/codes.bash
    git add -A
    run lint
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "tests/codes.bash"
    for code in SC2016 SC2030 SC2031; do assert_output_contains "${code}"; done
}

@test "one run reports the findings in scripts and in bats files" {
    # shellcheck disable=SC2016 # literal shell code
    printf '#!/usr/bin/env bash\nrm $1\n' > bad.sh
    bats_file tests/bad.bats '! grep -q x f' 'true'
    git add -A
    run lint
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "SC2086"
    assert_output_contains "SC2314"
}

@test "a finding only in a script fails although the bats files are clean" {
    # shellcheck disable=SC2016 # literal shell code
    printf '#!/usr/bin/env bash\nrm $1\n' > bad.sh
    git add -A
    run lint
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "SC2086"
}

@test "a repository without tests/ passes" {
    git rm -rqf tests
    [ ! -e tests ]
    run lint
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "good.sh"
}

@test "a tracked bats file that was deleted but not committed is skipped" {
    commit_all "all files"
    rm tests/good.bats
    run lint
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "good.bats"

    # The same with another bats file left to check
    bats_file tests/bad.bats '! grep -q x f' 'true'
    git add tests/bad.bats
    run lint
    [ "${status}" -ne 0 ] || fail "${output}"
    assert_output_contains "SC2314"
    assert_output_lacks "good.bats"
}

@test "outside a git checkout it fails instead of checking nothing" {
    rm -rf .git
    export GIT_CEILING_DIRECTORIES="${BATS_TEST_TMPDIR%/*}"
    run lint
    [ "${status}" -ne 0 ] || fail "${output}"
}
