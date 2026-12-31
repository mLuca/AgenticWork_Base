#!/usr/bin/env bats
# `just init-project` (ADR-0007): strips template-only paths from a fresh copy of the template.
# Each test copies the current working tree (tracked + untracked, not ignored) into a new repo.

setup() {
    load test_helper
    PROJ="${BATS_TEST_TMPDIR}/my-project"
    mkdir -p "${PROJ}"
    copy_template "${PROJ}"
    cd "${PROJ}" || return 1
    git_init
    commit_all "copy of the template"
    git remote add origin https://github.com/someone/my-project.git
}

# copy_template <folder>: the current working tree of the template, without ignored files.
# A folder mounted from the host belongs to another user there, and git refuses that without the user's
# configuration, which the tests don't read. So this one command trusts this one folder.
copy_template() {
    # shellcheck disable=SC2016 # $1 belongs to the inner sh
    (cd "${REPO_ROOT}" && git -c safe.directory="${REPO_ROOT}" ls-files -z -co --exclude-standard \
        | xargs -0 -I{} sh -c '[ -e "$1" ] && printf "%s\0" "$1"' _ {}) \
        | (cd "${REPO_ROOT}" && tar --null -T - -cf -) | tar -xf - -C "$1"
}

init_project() {
    just init-project
}

# Single paths without a naming rule. Everything that has one is covered by `leftovers`.
TEMPLATE_ONLY=(
    base-image
    .github/workflows/base-image.yml
    scripts/build-base-image.sh
    scripts/build-base-image.ps1
    explainer
    docs/reviews
    tests
    template.just
    .agentic-template
)

# Print template-only files by their naming rule, so that a new one is found without being listed here
# or in `init-project`: numbered specs, template-* rulesets and workflows, tpl-* tasks, scripts/template/.
leftovers() {
    find docs/specs .github/rulesets .github/workflows tasks scripts \( \
        -path 'docs/specs/[0-9][0-9][0-9][0-9]-*' ! -name 0000-template.md \
        -o -path '.github/*/template-*' \
        -o -path 'tasks/*' -name 'tpl-*' \
        -o -path scripts/template \) -print | sort
}

@test "the copy also works when the template's folder belongs to another user" {
    mkdir "${BATS_TEST_TMPDIR}/copy"
    unset GIT_CONFIG_COUNT # CI's own exception for this folder
    export GIT_TEST_ASSUME_DIFFERENT_OWNER=1
    run git -C "${REPO_ROOT}" ls-files
    [ "${status}" -ne 0 ] || fail "git doesn't refuse the folder, so this test shows nothing"
    assert_output_contains "dubious ownership"
    copy_template "${BATS_TEST_TMPDIR}/copy"
    [ -f "${BATS_TEST_TMPDIR}/copy/template.just" ] || fail "nothing was copied"
}

@test "removes every template-only path and keeps the project scaffold" {
    run init_project
    [ "${status}" -eq 0 ]
    for path in "${TEMPLATE_ONLY[@]}"; do
        [ ! -e "${path}" ] || fail "still present after init-project: ${path}"
    done
    for path in justfile AGENTS.md CLAUDE.md .devcontainer/Dockerfile .github/workflows/ci.yml \
        .github/rulesets/main.json .github/rulesets/approval-main.json docs/specs/0000-template.md docs/specs/README.md scripts/setup-github.sh scripts/captain.sh \
        .githooks/pre-push scripts/task-workflow.sh scripts/herdr-start.sh scripts/herdr-stop.sh scripts/update-cli.sh \
        scripts/validate-jsonc.js \
        .agenticwork.json scripts/agent-config.sh \
        .agents/skills/captain/SKILL.md docs/adr/0015-host-assistant-modes.md \
        tasks/001-configure-project-toolchain.md tasks/README.md docs/adr; do
        [ -e "${path}" ] || fail "missing after init-project: ${path}"
    done
}

@test "leaves no numbered specs, template-* rulesets or workflows, tpl-* tasks or scripts/template" {
    local left
    [ -n "$(leftovers)" ] || fail "the template has no template-only files: is the check broken?"
    init_project > /dev/null
    left="$(leftovers)"
    [ -z "${left}" ] || fail "init-project left template-only files; add them to its list in template.just:" "${left}"
}

@test "the leftovers check finds new template-only files of every kind" {
    local path
    init_project
    mkdir -p scripts/template
    for path in docs/specs/0099-x.md .github/rulesets/template-x.json .github/workflows/template-x.yml \
        tasks/tpl-099-x.md tasks/.worklogs/tpl-099.md scripts/template; do
        mkdir -p "$(dirname "${path}")"
        [ -e "${path}" ] || touch "${path}"
        leftovers | grep -qxF "${path}" || fail "not found: ${path}"
    done
    [ "$(leftovers | wc -l)" -eq 6 ] || fail "unexpected extra matches:" "$(leftovers)"
}

@test "writes a project README pinned to the base image tag and a github-actions-only dependabot" {
    local tag
    tag="$(sed -n 's/^ARG BASE_IMAGE_TAG=//p' .devcontainer/Dockerfile | head -n 1)"
    init_project
    grep -qx '# my-project' README.md
    grep -Fq "agentic-work-base:${tag}" README.md
    grep -Fq "base-image/v${tag}" README.md
    grep -q 'package-ecosystem: "github-actions"' .github/dependabot.yml
    [ "$(grep -c 'package-ecosystem' .github/dependabot.yml)" -eq 1 ]
}

@test "the tracked template version is one X.Y.Z line" {
    run grep -E '^[[:space:]]*version' .agentic-template
    [ "$(wc -l <<<"${output}")" -eq 1 ] || fail "${output}"
    [[ "${output}" =~ ^version=[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "${output}"
}

@test "the project README names the template release and the date" {
    local before after
    printf '# A comment\nversion=12.3.45\n' > .agentic-template
    before="$(date +%F)"
    init_project
    after="$(date +%F)" # another day if the test runs over midnight
    grep -F '`v12.3.45` or later' README.md | grep -E "initialized on (${before}|${after})" || fail "$(cat README.md)"
}

@test "a missing or malformed template version stops it before anything is removed" {
    local content
    for content in '# only a comment' 'version=' 'version=1.0' 'version=v1.0.0' 'version=1.0.0-rc1' 'version=1.0.0 ' \
        '# version=1.0.0' 'version=1.0.0\nversion=1.1.0'; do
        printf '%b\n' "${content}" > .agentic-template
        run init_project
        [ "${status}" -ne 0 ] || fail "accepted '${content}'"
        assert_output_contains "version=X.Y.Z"
        [ "$(git status --porcelain)" = " M .agentic-template" ] || fail "'${content}' changed files:" "$(git status --porcelain)"
    done
}

@test "leaves a justfile without template recipes that still parses" {
    init_project
    run just --list
    [ "${status}" -eq 0 ]
    assert_output_contains "handoff"
    assert_output_lacks "check-template"
    assert_output_lacks "init-project"
}

@test "keeps a project configuration that the derived project's gate accepts" {
    init_project
    run just validate-config
    [ "${status}" -eq 0 ]
    assert_output_contains ".agenticwork.json is valid"
}

@test "AGENTS.md and the skills that a project keeps name no spec that init-project deletes" {
    local found
    init_project > /dev/null
    found="$(grep -rnE '(spec |docs/specs/)000[1-9]' AGENTS.md .agents/skills || true)"
    [ -z "${found}" ] || fail "cite the ADR instead:" "${found}"
}

# --- the captain skill, as a project has it: only the script and ADR-0015 are left to explain it ---

SKILL=.agents/skills/captain/SKILL.md

captain_usage() { env -u AGENTIC_WORK_CONTAINER bash scripts/captain.sh --help; }

# Print "<command> <option>..." for each call in the skill. The options of exec and herdr end at the recipe or command.
skill_calls() {
    grep -oE 'captain\.sh [a-z][a-z-]*[^`]*' "${SKILL}" | sed -E 's/<[^>]*>/VALUE/g; s/[][]//g' | awk '{
        call = $2
        for (i = 3; i <= NF; i++) {
            if ($i ~ /^--[a-z]/) { call = call " " $i; if ($2 ~ /^(exec|herdr)$/) i++ }
            else if ($2 ~ /^(exec|herdr)$/) break
        }
        print call
    }'
}

@test "the captain skill uses only commands and options of captain.sh, and all of its commands" {
    local usage name options option synopsis calls
    init_project > /dev/null
    usage="$(captain_usage)"
    calls="$(skill_calls)"
    while read -r name options; do
        synopsis="$(grep -E "^  ${name} " <<<"${usage}")" || fail "captain.sh has no command '${name}'"
        for option in ${options}; do
            grep -qE -- "${option}([] ]|\$)" <<<"${synopsis}" || fail "'${name}' has no option ${option}:" "${synopsis}"
        done
    done <<<"${calls}"
    for name in register start stop status exec herdr check-pr merge; do
        grep -qE "^${name}( |\$)" <<<"${calls}" || fail "the skill doesn't show ${name}"
    done
}

@test "the check of the captain skill finds a wrong command and a wrong option" {
    init_project > /dev/null
    # shellcheck disable=SC2016 # Markdown
    printf '%s\n' '`captain.sh approve 5`' '`captain.sh stop --key <run key> --force`' '`captain.sh herdr --key <run key> agent read <pane> --lines 9`' > "${SKILL}"
    [ "$(skill_calls)" = $'approve\nstop --key --force\nherdr --key' ] || fail "$(skill_calls)"
}

@test "the captain skill explains every condition that check-pr and merge can name" {
    local named explained
    init_project > /dev/null
    named="$(sed -nE 's/.*[^a-z_]refuse ("([a-z ]+)"|([a-z]+)) ["$].*/\2\3/p' scripts/captain.sh | sort -u)"
    [ "$(wc -l <<<"${named}")" -gt 10 ] || fail "could not read the conditions:" "${named}"
    # The first column of the table can have several.
    explained="$(sed -nE 's/^\| (`[a-z ]+`(, `[a-z ]+`)*) \|.*/\1/p' "${SKILL}" | tr ',' '\n' | sed -E 's/^ *`|`$//g' | sort -u)"
    diff <(echo "${named}") <(echo "${explained}") || fail "< only in the script, > only in the skill"
}

@test "the captain skill names no CLI" {
    run grep -niE 'claude|codex|agy|antigravity|gemini|copilot' "${SKILL}"
    [ "${status}" -eq 1 ] || fail "${output}"
}

@test "refuses when origin points at AgenticWork_Base (https and ssh forms)" {
    local url
    for url in https://github.com/mLuca/AgenticWork_Base.git git@github.com:mLuca/AgenticWork_Base \
        https://github.com/fork/agenticwork_base/; do
        git remote set-url origin "${url}"
        run init_project
        [ "${status}" -ne 0 ] || fail "init-project ran with origin ${url}"
        assert_output_contains "refusing to strip the AgenticWork_Base template itself"
    done
    [ -d base-image ] && [ -f template.just ] && [ -f .agentic-template ]
    [ -z "$(git status --porcelain)" ]
}

@test "does not refuse a project whose name merely contains AgenticWork_Base" {
    git remote set-url origin https://github.com/someone/AgenticWork_Base-fork.git
    run init_project
    [ "${status}" -eq 0 ]
}

@test "refuses when the .agentic-template marker is missing" {
    rm .agentic-template && commit_all "no marker"
    run init_project
    [ "${status}" -ne 0 ]
    assert_output_contains ".agentic-template marker not found"
    [ -d base-image ] && [ -d tests ]
}

@test "a second run fails cleanly because the template recipes are gone" {
    init_project
    run init_project
    [ "${status}" -ne 0 ]
}
