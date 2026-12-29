#!/usr/bin/env bats
# scripts/template/release-check.sh and release-template.sh (tpl-043): check and tag a template release.
# `gh` is a small stateful fake, `origin` is a local bare repository behind a github.com URL.

setup() {
    load test_helper
    command -v jq >/dev/null || skip "jq not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN AGENTIC_WORK_CONTAINER

    HUB="${BATS_TEST_TMPDIR}/hub"
    ORIGIN="${BATS_TEST_TMPDIR}/origin.git"
    REAL_JQ="$(command -v jq)"
    export HUB ORIGIN REAL_JQ
    mkdir -p "${HUB}/rulesets"
    : > "${HUB}/gh.log"
    printf '{"nameWithOwner":"Acme/Widgets","viewerPermission":"ADMIN"}\n' > "${HUB}/repo.json"
    fake_gh
    # The host may have none of these.
    local tool
    for tool in just taskmd jq; do
        printf '#!/bin/sh\necho "%s called" >&2\nexit 97\n' "${tool}" > "${STUB_GH_DIR}/bin/${tool}"
        chmod +x "${STUB_GH_DIR}/bin/${tool}"
    done
    # Everything the scripts create with mktemp lands here.
    export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${TMPDIR}"

    git_init --bare "${ORIGIN}"
    R="${BATS_TEST_TMPDIR}/repo"
    git_init "${R}"
    cd "${R}" || return 1
    use_origin
    mkdir -p base-image scripts tasks/t/.worklogs docs/specs docs/adr
    cp -r "${REPO_ROOT}/scripts/template" scripts/
    printf '# marker\nversion=1.0.0\n' > .agentic-template
    printf '0.2.7\n' > base-image/VERSION
    printf 'FROM scratch\n' > base-image/Dockerfile
    task tpl-001 completed '"base-image", "approved"'
    printf '# Tasks\n\nstatus: in-progress\n' > tasks/README.md
    commit_all "the first release"
    git tag v1.0.0
    git tag base-image/v0.2.7
    printf '# marker\nversion=1.1.0\n' > .agentic-template
    commit_all "prepare 1.1.0"
    git push -q origin main v1.0.0 base-image/v0.2.7
    TAG=v1.1.0

    ruleset '.'
    required_checks "Tooling" "Approved & tagged"
    released_commit
}

use_origin() {
    git remote add origin https://github.com/acme/widgets.git 2>/dev/null \
        || git remote set-url origin https://github.com/acme/widgets.git
    git config "url.${ORIGIN}.insteadOf" https://github.com/acme/widgets.git
}

# task <id> <status> <tags>: a task file whose body looks like frontmatter, too.
task() {
    printf -- '---\nid: "%s"\ntitle: "Title of %s"\nstatus: %s\ntags: [%s]\n---\n\n# Body\n\n---\nstatus: in-progress\ntags: ["human"]\n---\n' \
        "$1" "$1" "$2" "$3" > "tasks/t/$1.md"
}

worklog() { printf '%s\n' "${@:2}" > "tasks/t/.worklogs/$1.md"; }

# The tip of origin's main is the release commit, with green checks.
released_commit() {
    COMMIT="$(git --git-dir="${ORIGIN}" rev-parse main)"
    checks '.'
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
    "api user "*) echo '{"login":"octocat"}' | out ;;
    "repo view "*) out < "${HUB}/repo.json" ;;
    *"repos/Acme/Widgets/rulesets?"*) "${REAL_JQ}" -s . "${HUB}/rulesets/11.json" | out ;;
    *"repos/Acme/Widgets/rulesets/11 "*) out < "${HUB}/rulesets/11.json" ;;
    *"repos/Acme/Widgets/rules/branches/main"*) out < "${HUB}/rules-main.json" ;;
    *"repos/Acme/Widgets/commits/"*"/check-runs?"*)
        sha="${call#*commits/}"
        file="${HUB}/checks-${sha%%/*}.json"
        [ -e "${file}" ] || { echo '{"check_runs":[]}' | out; exit; }
        if [[ "${call}" == *"check_name="* ]]; then
            # The server filters by the decoded name and answers with one page.
            name="${call#*check_name=}"
            name="${name%%&*}"
            name="$(printf '%b' "${name//%/\\x}")"
            "${REAL_JQ}" -s --arg name "${name}" '{check_runs: (map(.check_runs[]) | map(select(.name == $name)))}' "${file}" | out
        else
            # Several pages, as with --paginate: gh applies the filter to each one.
            out < "${file}"
        fi ;;
    "release create "*)
        [ ! -e "${HUB}/release-fail" ] || { echo "HTTP 502" >&2; exit 1; }
        git --git-dir="${ORIGIN}" rev-parse -q --verify "refs/tags/$3" >/dev/null \
            || { echo "tag $3 doesn't exist in the repo" >&2; exit 1; }
        echo "https://github.com/Acme/Widgets/releases/tag/untagged-1" ;;
    *) echo "fake gh: no route for $*" >&2; exit 99 ;;
esac
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
}

# ruleset <jq filter>: the ruleset of the release tags.
ruleset() {
    "${REAL_JQ}" -n '{id: 11, name: "Release tags", target: "tag", enforcement: "active", bypass_actors: [],
        conditions: {ref_name: {include: ["refs/tags/v*"], exclude: []}},
        rules: [{type: "update"}, {type: "deletion"}]}' | "${REAL_JQ}" "$1" > "${HUB}/rulesets/11.json"
}

# required_checks <name>...: one rule per name, as with several rulesets.
required_checks() {
    "${REAL_JQ}" -n '[{type: "deletion"}] + [$ARGS.positional[] | {type: "required_status_checks",
        parameters: {required_status_checks: [{context: ., integration_id: 15368}]}}]' --args "$@" > "${HUB}/rules-main.json"
}

# checks <jq filter>: the check runs on the release commit, one page per output of the filter.
checks() {
    "${REAL_JQ}" -n '{check_runs: [("Tooling", "Approved & tagged", "Optional") | {name: ., status: "completed",
        conclusion: "success", started_at: "2026-12-28T10:00:00Z", app: {slug: "github-actions"}}]}' \
        | "${REAL_JQ}" "$1" > "${HUB}/checks-${COMMIT}.json"
}

check() { run bash scripts/template/release-check.sh "$@"; }

# release <answer> [<argument>...]: run the tag script with <answer> as the human's input.
release() {
    local answer="$1"
    shift
    run bash scripts/template/release-template.sh "$@" <<<"${answer}"
}

origin_tag() { git --git-dir="${ORIGIN}" rev-parse -q --verify "refs/tags/${TAG}" || true; }
local_tag() { git rev-parse -q --verify "refs/tags/${TAG}" || true; }
release_calls() { grep '^release ' "${HUB}/gh.log" || true; }

assert_passed() { [ "${status}" -eq 0 ] || fail "exit ${status}:" "${output}"; }

# assert_check_fails <text>: exit 1 with the text.
assert_check_fails() {
    [ "${status}" -eq 1 ] || fail "exit ${status}:" "${output}"
    assert_output_contains "$1"
}

assert_clean() {
    [ -z "$(ls -A "${TMPDIR}")" ] || fail "left in TMPDIR:" "$(ls -A "${TMPDIR}")"
    [ ! -e .git/worktrees ] || fail ".git/worktrees was created"
}

# assert_stopped <text>: exit 1 with the text, without a new tag or release.
assert_stopped() {
    assert_check_fails "$1"
    [ -z "$(origin_tag)" ] || fail "tagged anyway:" "${output}"
    [ -z "$(release_calls)" ] || fail "created a release anyway:" "${output}"
    assert_clean
}

assert_released() {
    assert_passed
    [ "$(origin_tag)" = "${COMMIT}" ] || fail "tag on origin: $(origin_tag)" "${output}"
    [ "$(git --git-dir="${ORIGIN}" cat-file -t "refs/tags/${TAG}")" = commit ]
    assert_clean
}

# origin_only_tag <tag>: a tag on origin that `git fetch` doesn't bring here, because no branch has its commit.
origin_only_tag() {
    git --git-dir="${ORIGIN}" tag "$1" "$(git --git-dir="${ORIGIN}" commit-tree -m elsewhere 'main^{tree}')"
}

# --- release-check: failures -----------------------------------------------------

@test "release-check passes with 1.1.0 and v1.1.0 and changes nothing" {
    local before after
    before="$(git for-each-ref; git status --porcelain)"
    check 1.1.0
    assert_passed
    check v1.1.0
    assert_passed
    after="$(git for-each-ref; git status --porcelain)"
    [ "${before}" = "${after}" ]
    [ ! -s "${HUB}/gh.log" ]
}

@test "release-check needs exactly one X.Y.Z" {
    local bad
    for bad in "" 1.1 1.1.0-rc1 vv1.1.0 01.1.0; do
        check "${bad}"
        assert_check_fails "usage"
    done
    check
    assert_check_fails "usage"
    check 1.1.0 1.2.0
    assert_check_fails "usage"
}

@test "release-check fails when .agentic-template has another version, or it isn't committed" {
    check 1.2.0
    assert_check_fails "version=1.1.0"
    printf 'version=1.2.0\n' > .agentic-template
    check 1.2.0
    assert_check_fails "version=1.1.0"
    git rm -q --cached .agentic-template
    git commit -q -m "no marker"
    check 1.1.0
    assert_check_fails ".agentic-template"
}

@test "release-check fails unless the version is higher than every v* tag on GitHub" {
    origin_only_tag v1.1.0
    check 1.1.0
    assert_check_fails "v1.1.0"
    git --git-dir="${ORIGIN}" tag -d v1.1.0
    # Compared as numbers, not as text.
    origin_only_tag v1.10.0
    check 1.1.0
    assert_check_fails "v1.10.0"
    git --git-dir="${ORIGIN}" tag -d v1.10.0
    # An annotated tag, and a candidate of a later version.
    git --git-dir="${ORIGIN}" tag -a -m "annotated" v2.0.0 main
    check 1.1.0
    assert_check_fails "v2.0.0"
    git --git-dir="${ORIGIN}" tag -d v2.0.0
    origin_only_tag v1.2.0-rc1
    check 1.1.0
    assert_check_fails "v1.2.0-rc1"
    git --git-dir="${ORIGIN}" tag -d v1.2.0-rc1
    # A candidate of this version is lower than the version, and local tags don't count.
    origin_only_tag v1.1.0-rc1
    git tag v9.0.0
    check 1.1.0
    assert_passed
}

@test "release-check fails when the image tag is missing on GitHub, also if it exists locally" {
    git --git-dir="${ORIGIN}" tag -d base-image/v0.2.7
    [ -n "$(git tag -l base-image/v0.2.7)" ]
    check 1.1.0
    assert_check_fails "base-image/v0.2.7"
    assert_output_contains "release-base-image.sh"
}

@test "release-check fails when the image tag isn't an ancestor of origin/main" {
    # The same tree on another branch, so that only the ancestry is wrong.
    git switch -q -c elsewhere main~1
    git commit -q --allow-empty -m "not on main"
    git push -q -f origin HEAD:refs/tags/base-image/v0.2.7
    git switch -q main
    check 1.1.0
    assert_check_fails "origin/main"
    assert_output_lacks "differs"
}

@test "release-check says to fetch when the image tag's commit isn't here" {
    git --git-dir="${ORIGIN}" tag -d base-image/v0.2.7
    origin_only_tag base-image/v0.2.7
    check 1.1.0
    assert_check_fails "git fetch"
}

@test "release-check fails when base-image/ differs from the tagged one" {
    echo "# later" >> base-image/Dockerfile
    commit_all "change the image without a bump"
    git push -q origin main
    check 1.1.0
    assert_check_fails "differs"
    assert_output_contains "base-image/Dockerfile"
}

@test "release-check accepts an annotated image tag" {
    git --git-dir="${ORIGIN}" tag -d base-image/v0.2.7
    git --git-dir="${ORIGIN}" tag -a -m "annotated" base-image/v0.2.7 main~1
    check 1.1.0
    assert_passed
}

@test "release-check fails while a task is in progress or in review" {
    local state
    for state in in-progress in-review '"in-review"'; do
        task tpl-002 "${state}" '"docs"'
        commit_all "a task is ${state}"
        check 1.1.0
        assert_check_fails "tpl-002"
    done
    for state in pending blocked completed cancelled; do
        task tpl-002 "${state}" '"docs"'
        commit_all "a task is ${state}"
        check 1.1.0
        assert_passed
    done
}

@test "release-check reports all failures of one run" {
    task tpl-002 in-progress '"docs"'
    commit_all "a task is in progress"
    git --git-dir="${ORIGIN}" tag -d base-image/v0.2.7
    check 0.9.0
    assert_check_fails "version=1.1.0"
    assert_output_contains "v1.0.0"
    assert_output_contains "base-image/v0.2.7"
    assert_output_contains "tpl-002"
}

@test "release-check fails when origin can't be read" {
    mv "${ORIGIN}" "${ORIGIN}.gone"
    check 1.1.0
    assert_check_fails "could not read the tags of origin"
}

# --- release-check: the list for the human ---------------------------------------

@test "the list names open image and human tasks, open specs and ADRs that aren't implemented" {
    task tpl-002 pending '"template-maintenance", "base-image"'
    task tpl-003 blocked '"human"'
    task tpl-004 pending '"docs", "no-human-needed"'
    task tpl-005 completed '"human", "base-image"'
    printf '* **Status:** Draft | Approved\n' > docs/specs/0000-template.md
    printf '* **Status:** Draft\n' > docs/specs/0001-one.md
    printf '* **Status:** Approved (today)\n' > docs/specs/0002-two.md
    printf '* **Status:** Implemented; Approved before\n\n* **Status:** Draft\n' > docs/specs/0003-three.md
    printf '* **Status:** Accepted; not implemented yet\n' > docs/adr/0001-one.md
    printf '* **Status:** Accepted\n\nThis was not implemented yet.\n' > docs/adr/0002-two.md
    printf '* [0001-one.md](./0001-one.md) - Accepted, not implemented yet\n' > docs/adr/README.md
    commit_all "open work"
    check 1.1.0
    assert_passed
    local text
    for text in tpl-002 "Title of tpl-002" tpl-003 docs/specs/0001-one.md docs/specs/0002-two.md docs/adr/0001-one.md; do
        assert_output_contains "${text}"
    done
    for text in tpl-001 tpl-004 tpl-005 0000-template 0003-three 0002-two.md:3 docs/adr/0002 docs/adr/README; do
        assert_output_lacks "${text}"
    done
}

@test "the list shows the FOLLOW-UP lines of worklogs with fewer PROMOTED lines" {
    worklog tpl-010 "FOLLOW-UP: open one" "" "FOLLOW-UP: open two" "" "PROMOTED: open one -> tpl-011"
    worklog tpl-012 "FOLLOW-UP: a long story about a thing" "PROMOTED: the thing, reworded -> tpl-013"
    worklog tpl-014 "FOLLOW-UP: rejected idea" "PROMOTED: rejected idea -> declined: no change needed"
    worklog tpl-015 "Captain: the FOLLOW-UP: in the middle" "  FOLLOW-UP: indented" "No FOLLOW-UP."
    commit_all "worklogs"
    check 1.1.0
    assert_passed
    assert_output_contains "tpl-010"
    assert_output_contains "FOLLOW-UP: open one"
    assert_output_contains "FOLLOW-UP: open two"
    local text
    for text in tpl-012 tpl-014 tpl-015 "long story" "rejected idea" "in the middle" indented; do
        assert_output_lacks "${text}"
    done
}

@test "the list is the same whatever the user's git grep settings are" {
    task tpl-002 pending '"human"'
    worklog tpl-010 "FOLLOW-UP: open one"
    commit_all "open work"
    check 1.1.0
    local plain="${output}"
    assert_output_contains "tpl-002"
    git config color.ui always
    git config grep.column true
    git config grep.patternType fixed
    check 1.1.0
    assert_passed
    [ "${output}" = "${plain}" ] || fail "${output}"
}

# --- the tag script --------------------------------------------------------------

@test "tags the tip of origin/main, then creates a draft release with notes since the last one" {
    task tpl-002 pending '"human"'
    commit_all "open work"
    git push -q origin main
    released_commit
    release "${TAG}" 1.1.0
    assert_released
    assert_output_contains "${COMMIT}"
    assert_output_contains "tpl-002"
    assert_output_contains "https://github.com/Acme/Widgets/releases/tag/untagged-1"
    [ "$(release_calls)" = "release create v1.1.0 --repo Acme/Widgets --verify-tag --draft --generate-notes --notes-start-tag v1.0.0" ] \
        || fail "$(release_calls)"
}

@test "accepts v1.1.0, and leaves out the start tag for the first release" {
    git --git-dir="${ORIGIN}" tag -d v1.0.0
    release "${TAG}" v1.1.0
    assert_released
    [ "$(release_calls)" = "release create v1.1.0 --repo Acme/Widgets --verify-tag --draft --generate-notes" ] \
        || fail "$(release_calls)"
}

@test "works while local main is behind, dirty, and doesn't have the image tag's commit" {
    git clone -q "${ORIGIN}" "${BATS_TEST_TMPDIR}/other"
    (
        cd "${BATS_TEST_TMPDIR}/other" || exit 1
        printf '0.2.8\n' > base-image/VERSION
        commit_all "bump the image"
        git tag base-image/v0.2.8
        printf 'version=1.2.0\n' > .agentic-template
        commit_all "prepare 1.2.0"
        git push -q origin main base-image/v0.2.8
    )
    printf 'version=9.9.9\n' > .agentic-template
    local before
    before="$(git rev-parse main)"
    TAG=v1.2.0
    released_commit
    [ "${before}" != "${COMMIT}" ]
    release "${TAG}" 1.2.0
    assert_released
    [ "$(git rev-parse main)" = "${before}" ]
    [ "$(cat .agentic-template)" = version=9.9.9 ]
}

@test "sees tags that exist only on GitHub, and not those that exist only here" {
    origin_only_tag v1.2.0
    [ -z "$(git tag -l v1.2.0)" ]
    release "${TAG}" 1.1.0
    assert_stopped "v1.2.0"
    [ -z "$(git tag -l v1.2.0)" ]
    git --git-dir="${ORIGIN}" tag -d v1.2.0
    git --git-dir="${ORIGIN}" tag -d base-image/v0.2.7
    release "${TAG}" 1.1.0
    assert_stopped "base-image/v0.2.7"
}

@test "a wrong answer, an empty answer and end of input create no tag and no release" {
    local answer
    for answer in yes 1.1.0 "${TAG}x" ""; do
        release "${answer}" 1.1.0
        assert_stopped "No tag was created"
        [ -z "$(local_tag)" ]
    done
    run bash scripts/template/release-template.sh 1.1.0 </dev/null
    assert_stopped "No tag was created"
    [ -z "$(local_tag)" ]
}

@test "--dry-run runs the checks and creates neither tag nor release" {
    release "${TAG}" --dry-run 1.1.0
    assert_passed
    assert_output_contains "would tag ${COMMIT}"
    [ -z "$(local_tag)$(origin_tag)$(release_calls)" ]
    assert_clean
    checks '.check_runs[0].conclusion = "failure"'
    release "${TAG}" 1.1.0 --dry-run
    assert_stopped "Tooling"
}

@test "a failed release leaves the tag and prints the command to repeat" {
    touch "${HUB}/release-fail"
    release "${TAG}" 1.1.0
    assert_check_fails "gh release create v1.1.0 --repo Acme/Widgets --verify-tag --draft --generate-notes --notes-start-tag v1.0.0"
    assert_output_contains "HTTP 502"
    [ "$(origin_tag)" = "${COMMIT}" ]
    assert_clean
}

@test "a failed push creates no release" {
    printf '#!/bin/sh\nexit 1\n' > "${ORIGIN}/hooks/pre-receive"
    chmod +x "${ORIGIN}/hooks/pre-receive"
    release "${TAG}" 1.1.0
    assert_stopped "could not push"
    [ -z "$(local_tag)" ]
}

@test "stops while a required check is missing, pending or failed on the commit" {
    checks 'del(.check_runs[1])'
    release "${TAG}" 1.1.0
    assert_stopped "Approved & tagged"
    checks '.check_runs[1] += {status: "in_progress", conclusion: null}'
    release "${TAG}" 1.1.0
    assert_stopped "still running"
    checks '.check_runs[1].conclusion = "failure"'
    release "${TAG}" 1.1.0
    assert_stopped "failure"
    # GitHub Actions has to run it, and it has to run on this commit.
    checks '.check_runs[1].app.slug = "someone-else"'
    release "${TAG}" 1.1.0
    assert_stopped "hasn't run"
    checks '.'
    mv "${HUB}/checks-${COMMIT}.json" "${HUB}/checks-$(git rev-parse main~1).json"
    release "${TAG}" 1.1.0
    assert_stopped "hasn't run"
}

@test "stops when the rulesets require no check on main" {
    required_checks
    release "${TAG}" 1.1.0
    assert_stopped "no required checks"
}

@test "stops while any other check on the commit is pending or failed, also on a later page" {
    local state
    for state in '{conclusion: "failure"}' '{conclusion: "cancelled"}' '{conclusion: "timed_out"}' '{status: "queued", conclusion: null, started_at: null}'; do
        checks ".check_runs[2] += ${state}"
        release "${TAG}" 1.1.0
        assert_stopped "Optional"
        checks "., {check_runs: [.check_runs[2] + {name: \"Page two\"} + ${state}]}"
        release "${TAG}" 1.1.0
        assert_stopped "Page two"
    done
}

@test "a missing smoke build, skipped checks and an older failure don't stop it" {
    # No fixture has the smoke build. The older failure is on another page than the rerun.
    checks '(.check_runs[2].conclusion = "skipped" | .check_runs += [.check_runs[2] + {name: "Neutral", conclusion: "neutral"}]),
        {check_runs: [.check_runs[2] + {conclusion: "failure", started_at: "2026-12-27T10:00:00Z"}]}'
    release "${TAG}" 1.1.0
    assert_released
}

@test "stops without an active ruleset for v* with update and deletion" {
    local filter
    for filter in '.enforcement = "disabled"' '.rules = [{type: "deletion"}]' '.rules = [{type: "update"}]' \
        '.conditions.ref_name.include = ["refs/tags/base-image/v*"]'; do
        ruleset "${filter}"
        release "${TAG}" 1.1.0
        assert_stopped "setup-github"
    done
}

@test "refuses the container and logins without admin rights" {
    AGENTIC_WORK_CONTAINER=1 release "${TAG}" 1.1.0
    assert_stopped "on the host"
    printf '{"nameWithOwner":"Acme/Widgets","viewerPermission":"WRITE"}\n' > "${HUB}/repo.json"
    release "${TAG}" 1.1.0
    assert_stopped "role WRITE"
}

@test "stops when a local tag of that name is at another commit" {
    git tag "${TAG}" main~1
    release "${TAG}" 1.1.0
    assert_stopped "git tag -d ${TAG}"
}

@test "a missing version and unknown options are usage errors" {
    release "${TAG}"
    assert_stopped "usage"
    release "${TAG}" 1.1
    assert_stopped "usage"
    release "${TAG}" 1.1.0 --yes
    assert_stopped "usage"
    release "${TAG}" 1.1.0 1.1.0
    assert_stopped "usage"
}
