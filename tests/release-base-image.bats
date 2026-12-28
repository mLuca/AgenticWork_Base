#!/usr/bin/env bats
# scripts/template/release-base-image.sh (tpl-041): builds, verifies and tags a base image release.
# `gh` and `docker` are small stateful fakes, `origin` is a local bare repository behind a github.com URL.

setup() {
    load test_helper
    command -v jq >/dev/null || skip "jq not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN AGENTIC_WORK_CONTAINER IMAGE_NAME

    HUB="${BATS_TEST_TMPDIR}/hub"
    REAL_JQ="$(command -v jq)"
    export HUB REAL_JQ
    mkdir -p "${HUB}/rulesets" "${HUB}/images"
    : > "${HUB}/gh.log"
    : > "${HUB}/docker.log"
    printf '{"nameWithOwner":"Acme/Widgets","viewerPermission":"ADMIN"}\n' > "${HUB}/repo.json"
    fake_gh
    fake_docker
    # The host may have none of these.
    local tool
    for tool in just taskmd jq; do
        printf '#!/bin/sh\necho "%s called" >&2\nexit 97\n' "${tool}" > "${STUB_GH_DIR}/bin/${tool}"
        chmod +x "${STUB_GH_DIR}/bin/${tool}"
    done
    # Everything the script creates with mktemp lands here.
    export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${TMPDIR}"

    ORIGIN="${BATS_TEST_TMPDIR}/origin.git"
    git_init --bare "${ORIGIN}"
    R="${BATS_TEST_TMPDIR}/repo"
    git_init "${R}"
    cd "${R}" || return 1
    git remote add origin https://github.com/acme/widgets.git
    git config "url.${ORIGIN}.insteadOf" https://github.com/acme/widgets.git

    mkdir -p base-image scripts
    cp "${REPO_ROOT}/scripts/build-base-image.sh" scripts/
    cp -r "${REPO_ROOT}/scripts/template" scripts/ 2>/dev/null || true
    release_version 0.2.5
    git tag base-image/v0.2.5
    release_version 0.2.6
    COMMIT="$(git rev-parse HEAD)"
    echo "later" > notes.md
    commit_all "a later commit on main that leaves the image alone"
    git push -q origin main base-image/v0.2.5
    TAG=base-image/v0.2.6

    ruleset 11 "Base image tags"
    check_run success
}

# Merge a task branch that sets base-image/VERSION, as a PR does.
release_version() {
    git switch -q -C task/bump
    printf '%s\n' "$1" > base-image/VERSION
    printf 'FROM scratch\n# %s\n' "$1" > base-image/Dockerfile
    commit_all "bump to $1"
    git switch -q main 2>/dev/null || git switch -q -c main
    git merge -q --no-ff -m "Merge bump to $1" task/bump
}

fake_gh() {
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
call="$*"
echo "${call}" >> "${HUB}/gh.log"
filter=.
args=("$@")
for ((i = 0; i < $#; i++)); do [ "${args[i]}" != --jq ] || filter="${args[i + 1]}"; done
out() { "${REAL_JQ}" -rc "${filter}"; }
case "${call}" in
    "api user "*)
        [ ! -e "${HUB}/logged-out" ] || { echo "gh: To get started, run: gh auth login" >&2; exit 4; }
        echo '{"login":"octocat"}' | out ;;
    "repo view "*) out < "${HUB}/repo.json" ;;
    *"repos/Acme/Widgets/rulesets?"*)
        "${REAL_JQ}" -s 'map({id, name, target, enforcement})' /dev/null $(ls "${HUB}"/rulesets/*.json 2>/dev/null) | out ;;
    *"repos/Acme/Widgets/rulesets/"*)
        id="${call#*rulesets/}"
        out < "${HUB}/rulesets/${id%% *}.json" ;;
    *"repos/Acme/Widgets/commits/"*"/check-runs?"*)
        sha="${call#*commits/}"
        file="${HUB}/checks-${sha%%/*}.json"
        if [ -e "${file}" ]; then out < "${file}"; else echo '{"check_runs":[]}' | out; fi ;;
    *) echo "fake gh: no route for $*" >&2; exit 99 ;;
esac
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
}

# Images are files in $HUB/images holding "<revision>|<version>". A build keeps a copy of its context.
fake_docker() {
    cat > "${STUB_GH_DIR}/bin/docker" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "${HUB}/docker.log"
[ ! -e "${HUB}/docker-down" ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
image() { printf '%s/images/%s' "${HUB}" "${1//:/_}"; }
case "$1 $2" in
    "images -q") [ ! -e "$(image "$3")" ] || echo 0123456789ab ;;
    "image inspect")
        [ "$3" = --format ] && [ "$4" = '{{ index .Config.Labels "org.opencontainers.image.revision" }}|{{ index .Config.Labels "org.opencontainers.image.version" }}' ] \
            || { echo "fake docker: unexpected format $4" >&2; exit 99; }
        cat "$(image "$5")" ;;
    "build "*)
        shift
        revision="" version="" tags=() context=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --label)
                    case "$2" in
                        *.revision=*) revision="${2#*=}" ;;
                        *.version=*) version="${2#*=}" ;;
                    esac
                    shift 2 ;;
                -t) tags+=("$2"); shift 2 ;;
                *) context="$1"; shift ;;
            esac
        done
        cp -r "${context}" "${HUB}/context"
        [ ! -e "${HUB}/build-fail" ] || { echo "build failed" >&2; exit 1; }
        [ ! -e "${HUB}/wrong-label" ] || revision=0000000
        for tag in "${tags[@]}"; do echo "${revision}|${version}" > "$(image "${tag}")"; done ;;
    *) echo "fake docker: $*" >&2; exit 99 ;;
esac
STUB
    chmod +x "${STUB_GH_DIR}/bin/docker"
}

# ruleset <id> <name> [<extra jq filter>]
ruleset() {
    "${REAL_JQ}" -n --argjson id "$1" --arg name "$2" '{id: $id, name: $name, target: "tag", enforcement: "active",
        bypass_actors: [], conditions: {ref_name: {include: ["refs/tags/base-image/v*"], exclude: []}},
        rules: [{type: "update"}, {type: "deletion"}]}' | "${REAL_JQ}" "${3:-.}" > "${HUB}/rulesets/$1.json"
}

# check_run <conclusion> [<extra jq filter>]: the smoke build on the release commit.
check_run() {
    "${REAL_JQ}" -n --arg c "$1" '{check_runs: [{name: "Build and verify agentic-work-base", status: "completed",
        conclusion: $c, started_at: "2026-12-28T10:00:00Z", app: {slug: "github-actions"}}]}' \
        | "${REAL_JQ}" "${2:-.}" > "${HUB}/checks-${COMMIT}.json"
}

image() { printf '%s|%s\n' "$1" "$2" > "${HUB}/images/agentic-work-base_$2"; }

# release <answer> [<option>...]: run the script with <answer> as the human's input ("" is an empty line).
release() {
    local answer="$1"
    shift
    run bash scripts/template/release-base-image.sh "$@" <<<"${answer}"
}

local_tag() { git rev-parse -q --verify "refs/tags/${TAG}" || true; }
origin_tag() { git --git-dir="${ORIGIN}" rev-parse -q --verify "refs/tags/${TAG}" || true; }
builds() { grep -c '^build ' "${HUB}/docker.log" || true; }

assert_clean() {
    [ -z "$(ls -A "${TMPDIR}")" ] || fail "left in TMPDIR:" "$(ls -A "${TMPDIR}")"
    [ ! -e .git/worktrees ] || fail ".git/worktrees was created"
}

# assert_released: success, and the lightweight tag is on the release commit on both sides.
assert_released() {
    [ "${status}" -eq 0 ] || fail "exit ${status}:" "${output}"
    [ "$(local_tag)" = "${COMMIT}" ] || fail "local tag: $(local_tag)" "${output}"
    [ "$(origin_tag)" = "${COMMIT}" ] || fail "tag on origin: $(origin_tag)" "${output}"
    assert_clean
}

# assert_stopped <text>: exit 1 with the text, before any build and without a tag on origin.
assert_stopped() {
    [ "${status}" -eq 1 ] || fail "exit ${status}:" "${output}"
    assert_output_contains "$1"
    [ "$(builds)" -eq 0 ] || fail "built anyway:" "${output}"
    [ -z "$(origin_tag)" ] || fail "tagged anyway:" "${output}"
    assert_clean
}

# --- the release -----------------------------------------------------------------

@test "builds from the merge commit and tags it there, whatever the checkout holds" {
    git switch -q -c task/other
    printf '9.9.9\n' > base-image/VERSION
    commit_all "another branch"
    printf 'dirty\n' > base-image/Dockerfile
    release "${TAG}"
    assert_released
    [ "$(cat "${HUB}/images/agentic-work-base_0.2.6")" = "${COMMIT}|0.2.6" ]
    [ "$(cat "${HUB}/context/Dockerfile")" = "$(git show "${COMMIT}:base-image/Dockerfile")" ]
    [ "$(cat "${HUB}/context/VERSION")" = 0.2.6 ]
    assert_output_contains "${COMMIT}"
    # The checkout is as it was.
    [ "$(git branch --show-current)" = task/other ]
    [ "$(cat base-image/Dockerfile)" = dirty ]
}

@test "fetches origin first, so a stale checkout releases what is on GitHub" {
    git clone -q "${ORIGIN}" "${BATS_TEST_TMPDIR}/other"
    (cd "${BATS_TEST_TMPDIR}/other" && release_version 0.2.7 && git push -q origin main)
    TAG=base-image/v0.2.7
    COMMIT="$(git --git-dir="${ORIGIN}" rev-parse main)"
    check_run success
    release "${TAG}"
    assert_released
}

@test "the tag is lightweight and pushed alone, also with tag.gpgSign and push.followTags" {
    git config tag.gpgSign true
    git config push.followTags true
    git -c tag.gpgSign=false tag -a -m "mine" private-tag HEAD
    release "${TAG}"
    assert_released
    [ "$(git cat-file -t "refs/tags/${TAG}")" = commit ]
    [ -z "$(git --git-dir="${ORIGIN}" tag -l private-tag)" ]
}

@test "ignores IMAGE_NAME from the environment" {
    export IMAGE_NAME=something-else
    release "${TAG}"
    assert_released
    [ -e "${HUB}/images/agentic-work-base_0.2.6" ]
}

@test "nothing to do when the tag is on GitHub at the same commit, lightweight or annotated" {
    git push -q origin "${COMMIT}:refs/tags/${TAG}"
    release ""
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "nothing to do"
    [ "$(builds)" -eq 0 ]

    git --git-dir="${ORIGIN}" tag -d "${TAG}"
    git --git-dir="${ORIGIN}" tag -a -m "annotated" "${TAG}" "${COMMIT}"
    git tag -d "${TAG}" 2>/dev/null || true
    release ""
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "nothing to do"
    [ "$(builds)" -eq 0 ]
    assert_clean
}

# --- the human's answer ----------------------------------------------------------

@test "a wrong answer, an empty answer and end of input create no tag" {
    local answer
    for answer in "yes" "0.2.6" "${TAG}x" ""; do
        release "${answer}"
        [ "${status}" -eq 1 ] || fail "answer '${answer}': exit ${status}" "${output}"
        assert_output_contains "No tag was created"
        [ -z "$(local_tag)$(origin_tag)" ] || fail "answer '${answer}' created a tag"
    done
    run bash scripts/template/release-base-image.sh </dev/null
    [ "${status}" -eq 1 ]
    assert_output_contains "No tag was created"
    [ -z "$(local_tag)$(origin_tag)" ]
    assert_clean
}

@test "a second run after an aborted confirmation reuses the image" {
    release "no"
    [ "$(builds)" -eq 1 ]
    release "${TAG}"
    assert_released
    [ "$(builds)" -eq 1 ]
    assert_output_contains "agentic-work-base:0.2.6 already"
}

@test "a failed push removes the local tag that this run created" {
    printf '#!/bin/sh\necho "no tags today" >&2\nexit 1\n' > "${ORIGIN}/hooks/pre-receive"
    chmod +x "${ORIGIN}/hooks/pre-receive"
    release "${TAG}"
    [ "${status}" -eq 1 ] || fail "exit ${status}:" "${output}"
    assert_output_contains "could not push ${TAG}"
    [ -z "$(local_tag)$(origin_tag)" ]
    assert_clean

    # A tag that was there before stays.
    git tag "${TAG}" "${COMMIT}"
    release "${TAG}"
    [ "${status}" -eq 1 ]
    [ "$(local_tag)" = "${COMMIT}" ]
}

@test "uses a local tag that already points at the release commit" {
    git tag "${TAG}" "${COMMIT}"
    release "${TAG}"
    assert_released
}

# --- stops before the build ------------------------------------------------------

@test "refuses to run inside the container" {
    export AGENTIC_WORK_CONTAINER=1
    release "${TAG}"
    assert_stopped "on the host"
    [ ! -s "${HUB}/gh.log" ]
}

@test "needs gh and docker on PATH" {
    local bin="${BATS_TEST_TMPDIR}/bin" tool missing
    mkdir "${bin}"
    for tool in bash git dirname; do ln -s "$(command -v "${tool}")" "${bin}/${tool}"; done
    for missing in gh docker; do
        rm -f "${bin}/gh" "${bin}/docker"
        [ "${missing}" = gh ] || ln -s "${STUB_GH_DIR}/bin/gh" "${bin}/gh"
        [ "${missing}" = docker ] || ln -s "${STUB_GH_DIR}/bin/docker" "${bin}/docker"
        run env PATH="${bin}" bash scripts/template/release-base-image.sh
        assert_stopped "${missing} not found"
    done
}

@test "needs a gh login with the role ADMIN" {
    printf '{"nameWithOwner":"Acme/Widgets","viewerPermission":"WRITE"}\n' > "${HUB}/repo.json"
    release "${TAG}"
    assert_stopped "role WRITE"
    printf '{"nameWithOwner":"Acme/Widgets","viewerPermission":null}\n' > "${HUB}/repo.json"
    release "${TAG}"
    assert_stopped "role NONE"
    touch "${HUB}/logged-out"
    release "${TAG}"
    assert_stopped "gh auth login"
}

@test "stops when gh looks at another repository than origin" {
    printf '{"nameWithOwner":"upstream/widgets","viewerPermission":"ADMIN"}\n' > "${HUB}/repo.json"
    release "${TAG}"
    assert_stopped "gh repo set-default"
}

@test "stops when origin cannot be fetched" {
    mv "${ORIGIN}" "${ORIGIN}.gone"
    run bash scripts/template/release-base-image.sh <<<"${TAG}"
    [ "${status}" -eq 1 ]
    assert_output_contains "could not fetch origin"
    [ "$(builds)" -eq 0 ]
}

@test "stops when base-image/ changed after the version bump" {
    echo "# sneaky" >> base-image/Dockerfile
    commit_all "change the image without a bump"
    git push -q origin main
    release "${TAG}"
    assert_stopped "without a version bump"
    assert_output_contains "base-image/Dockerfile"
}

@test "stops when VERSION is not X.Y.Z" {
    release_version "0.2.7-rc1"
    git push -q origin main
    release "${TAG}"
    assert_stopped "0.2.7-rc1"
}

@test "stops in a shallow clone, where the release commit can't be found reliably" {
    git clone -q --depth 1 "file://${ORIGIN}" "${BATS_TEST_TMPDIR}/shallow"
    cd "${BATS_TEST_TMPDIR}/shallow"
    git remote set-url origin https://github.com/acme/widgets.git
    git config "url.${ORIGIN}.insteadOf" https://github.com/acme/widgets.git
    release "${TAG}"
    assert_stopped "shallow"
}

@test "stops when the tag is on GitHub at another commit, lightweight or annotated" {
    local other
    other="$(git rev-parse origin/main)"
    git push -q origin "${other}:refs/tags/${TAG}"
    release "${TAG}"
    [ "${status}" -eq 1 ] || fail "${output}"
    assert_output_contains "${other}"
    [ "$(builds)" -eq 0 ]

    git --git-dir="${ORIGIN}" tag -d "${TAG}"
    git --git-dir="${ORIGIN}" tag -a -m "annotated" "${TAG}" "${other}"
    git tag -d "${TAG}" 2>/dev/null || true
    release "${TAG}"
    [ "${status}" -eq 1 ]
    assert_output_contains "${other}"
    [ "$(builds)" -eq 0 ]
}

@test "stops when a local tag of that name is at another commit" {
    git tag "${TAG}" HEAD
    release "${TAG}"
    assert_stopped "git tag -d ${TAG}"
    [ "$(local_tag)" = "$(git rev-parse HEAD)" ]
}

@test "a ruleset with bypass actors passes and they are printed" {
    ruleset 11 "Base image tags" '.bypass_actors = [{actor_type: "RepositoryRole", actor_id: 5, bypass_mode: "always"}] | .rules += [{type: "creation"}]'
    release "${TAG}"
    assert_released
    assert_output_contains "RepositoryRole 5 (always)"
}

@test "stops unless one active ruleset covers the tags with update and deletion" {
    local filter
    for filter in '.enforcement = "disabled"' '.enforcement = "evaluate"' '.rules = [{type: "deletion"}]' '.rules = [{type: "update"}]' \
        '.conditions.ref_name.include = ["refs/tags/v*"]' '.conditions.ref_name.exclude = ["refs/tags/base-image/v0.2.6"]' '.target = "branch"'; do
        ruleset 11 "Base image tags" "${filter}"
        release "${TAG}"
        assert_stopped "setup-github"
    done
    rm "${HUB}/rulesets/11.json"
    release "${TAG}"
    assert_stopped "setup-github"
    # Another ruleset in front of the right one doesn't matter.
    ruleset 10 "Release tags" '.conditions.ref_name.include = ["refs/tags/v*"]'
    ruleset 11 "All tags" '.conditions.ref_name.include = ["~ALL"]'
    release "${TAG}" --dry-run
    [ "${status}" -eq 0 ] || fail "${output}"
    ruleset 11 "Base image tags"
    release "${TAG}"
    assert_released
}

@test "stops unless the smoke build succeeded on the release commit" {
    check_run failure
    release "${TAG}"
    assert_stopped "failure"
    check_run "" '.check_runs[0] += {status: "in_progress", conclusion: null}'
    release "${TAG}"
    assert_stopped "still running"
    # A success of another app, or on another commit, doesn't count.
    check_run success '.check_runs[0].app.slug = "someone-else"'
    release "${TAG}"
    assert_stopped "hasn't run"
    mv "${HUB}/checks-${COMMIT}.json" "${HUB}/checks-$(git rev-parse origin/main).json"
    release "${TAG}"
    assert_stopped "hasn't run"
}

@test "the latest smoke build on the commit counts" {
    local older='.check_runs += [.check_runs[0] + {started_at: "2026-12-27T10:00:00Z", conclusion: "failure"}]'
    check_run failure "${older/failure/success}"
    release "${TAG}"
    assert_stopped "failure"
    check_run success '.check_runs += [.check_runs[0] + {status: "queued", started_at: null, conclusion: null}]'
    release "${TAG}"
    assert_stopped "still running"
    check_run success "${older}"
    release "${TAG}"
    assert_released
}

@test "stops when docker doesn't answer" {
    touch "${HUB}/docker-down"
    release "${TAG}"
    assert_stopped "Docker"
}

@test "a local image with other labels stops the script and explains --force" {
    image "$(git rev-parse HEAD)" 0.2.6
    release "${TAG}"
    assert_stopped "--force"
    release "${TAG}" --force
    assert_released
    [ "$(cat "${HUB}/images/agentic-work-base_0.2.6")" = "${COMMIT}|0.2.6" ]
}

@test "unknown options are usage errors" {
    release "${TAG}" --yes
    assert_stopped "usage"
    release "${TAG}" 0.2.6
    assert_stopped "usage"
}

# --- failures during the build ---------------------------------------------------

@test "a failed build and wrong labels create no tag and leave no folder" {
    touch "${HUB}/build-fail"
    release "${TAG}"
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "the build failed"
    [ -z "$(local_tag)$(origin_tag)" ]
    assert_clean

    rm -r "${HUB}/build-fail" "${HUB}/context"
    touch "${HUB}/wrong-label"
    release "${TAG}"
    [ "${status}" -eq 1 ]
    assert_output_contains "0000000"
    [ -z "$(local_tag)$(origin_tag)" ]
    assert_clean
}

# --- dry run ---------------------------------------------------------------------

@test "--dry-run runs the checks and prints the plan without building or tagging" {
    release "${TAG}" --dry-run
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "would build agentic-work-base:0.2.6"
    assert_output_contains "would tag ${COMMIT}"
    [ "$(builds)" -eq 0 ]
    [ -z "$(local_tag)$(origin_tag)" ]
    assert_clean

    image "${COMMIT}" 0.2.6
    release "${TAG}" --dry-run
    [ "${status}" -eq 0 ]
    assert_output_contains "agentic-work-base:0.2.6 already"
    assert_output_lacks "would build"
    [ "$(builds)" -eq 0 ]
    [ -z "$(local_tag)$(origin_tag)" ]

    check_run failure
    release "${TAG}" --dry-run
    assert_stopped "failure"
}
