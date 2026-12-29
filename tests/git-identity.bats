#!/usr/bin/env bats
# .devcontainer/git-identity.sh (tpl-010, ADR-0011): keeps the per-project identity volume
# (~/.config/git/config) identity-only, seeds it once from a VS Code-copied ~/.gitconfig, and
# warns when no identity is set. Runs against a throw-away $HOME.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}/.config/git"   # the volume mount point
    VOL="${HOME}/.config/git/config"
    # Real global-config resolution for this script: git reads ~/.config/git/config and ~/.gitconfig.
    unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
}

identity() {
    bash "${REPO_ROOT}/.devcontainer/git-identity.sh"
}

@test "seeds the volume from a VS Code-copied ~/.gitconfig, identity only" {
    printf '[user]\n\tname = Host User\n\temail = host@example.invalid\n[credential]\n\thelper = store\n' > "${HOME}/.gitconfig"
    run identity
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "persisted"
    assert_output_contains "seeded from ~/.gitconfig"
    [ "$(git config --file "${VOL}" user.name)" = "Host User" ]
    [ "$(git config --file "${VOL}" user.email)" = "host@example.invalid" ]
    run git config --file "${VOL}" --list
    assert_output_lacks "credential"
}

@test "keeps an identity already on the volume and ignores ~/.gitconfig for it" {
    git config --file "${VOL}" user.name "Vol User"
    git config --file "${VOL}" user.email "vol@example.invalid"
    printf '[user]\n\tname = Host User\n\temail = host@example.invalid\n' > "${HOME}/.gitconfig"
    run identity
    [ "${status}" -eq 0 ]
    [ "$(git config --file "${VOL}" user.name)" = "Vol User" ]
    [ "$(git config --file "${VOL}" user.email)" = "vol@example.invalid" ]
}

@test "drops everything but user.name and user.email from the volume file" {
    printf '[user]\n\tname = Vol User\n\temail = vol@example.invalid\n\tsigningkey = ABC\n[credential]\n\thelper = store\n[core]\n\tfsmonitor = /tmp/evil\n\thooksPath = /tmp/hooks\n[alias]\n\tst = !sh -c id\n' > "${VOL}"
    run identity
    [ "${status}" -eq 0 ]
    run git config --file "${VOL}" --list
    [ "${output}" = $'user.name=Vol User\nuser.email=vol@example.invalid' ] || fail "left: ${output}"
}

@test "the persisted identity is what git uses for commits without ~/.gitconfig" {
    git config --file "${VOL}" user.name "Vol User"
    git config --file "${VOL}" user.email "vol@example.invalid"
    identity >/dev/null
    git_init repo
    run git -C repo var GIT_COMMITTER_IDENT
    [ "${status}" -eq 0 ]
    assert_output_contains "Vol User <vol@example.invalid>"
    [ -z "$(git -C repo config --local --get-regexp '^user\.' || true)" ] || fail "wrote into the repo config"
}

@test "warns with the setup commands and succeeds when no identity is set" {
    run identity
    [ "${status}" -eq 0 ]
    assert_output_contains "WARNING"
    assert_output_contains "git config --file ~/.config/git/config user.name"
    run git config --file "${VOL}" --list
    [ -z "${output}" ]
}

@test "a half identity is kept but still warned about" {
    git config --file "${VOL}" user.name "Vol User"
    run identity
    [ "${status}" -eq 0 ]
    assert_output_contains "WARNING"
    [ "$(git config --file "${VOL}" user.name)" = "Vol User" ]
}

@test "does nothing when the volume is not mounted" {
    rm -rf "${HOME}/.config/git"
    printf '[user]\n\tname = Host User\n\temail = host@example.invalid\n' > "${HOME}/.gitconfig"
    run identity
    [ "${status}" -eq 0 ]
    assert_output_contains "not mounted"
    [ ! -e "${HOME}/.config/git" ]
}

@test "devcontainer wiring: volume mounted at ~/.config/git, mount point in the base image, script run" {
    grep -Eq '"source=agenticwork-git-identity-\$\{devcontainerId\},target=/home/dev/\.config/git,type=volume"' \
        "${REPO_ROOT}/.devcontainer/devcontainer.json" || fail "mount missing in devcontainer.json"
    # Next to the other mount points, which the base image creates as its last USER: dev.
    [ "$(grep '^USER ' "${REPO_ROOT}/base-image/Dockerfile")" = 'USER "${USERNAME}"' ] || fail "base-image/Dockerfile switches the user again"
    awk '/^USER / {user=1} user && /^ *"\/home\/\$\{USERNAME\}\/\.config\/git"( \\)?$/ {found=1} END {exit !found}' \
        "${REPO_ROOT}/base-image/Dockerfile" || fail "mount point not created as dev in base-image/Dockerfile"
    ! grep -v '^#' "${REPO_ROOT}/.devcontainer/Dockerfile" | grep -F .config/git || fail ".devcontainer/Dockerfile still creates it"
    grep -q 'git-identity.sh' "${REPO_ROOT}/.devcontainer/post-create.sh" || fail "post-create.sh does not run git-identity.sh"
}

# base-image.yml runs the suite in the image it has just built, where nothing is mounted yet.
@test "in the image, the mount point exists and belongs to dev" {
    [ "${AGENTIC_WORK_CONTAINER:-}" = 1 ] || skip "not in an AgenticWork container"
    [ "$(stat -c %U:%G /home/dev/.config/git)" = dev:dev ] || fail "$(ls -ld /home/dev/.config/git)"
}
