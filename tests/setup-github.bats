#!/usr/bin/env bats
# scripts/setup-github.sh and the tracked rulesets (spec 0001 §4.2, §4.9, §5, §8).
# `gh` is replaced by a small stateful fake GitHub that applies the script's real --jq filters.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    command -v jq >/dev/null || skip "jq not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN AGENTIC_WORK_CONTAINER

    HUB="${BATS_TEST_TMPDIR}/hub"
    CALLS="${HUB}/calls.log"
    REAL_JQ="$(command -v jq)"
    export HUB CALLS REAL_JQ
    mkdir -p "${HUB}/rulesets"
    : > "${CALLS}"
    printf '{"nameWithOwner":"acme/widgets","viewerPermission":"ADMIN","isPrivate":false,"deleteBranchOnMerge":false}\n' > "${HUB}/repo.json"
    checks_on_main "Workflow & Tooling Checks" "Completed tasks carry the approved tag" "Base Image Pin & Version Checks"
    fake_github
    # The script may use only bash, git and gh.
    printf '#!/bin/sh\necho "jq called" >&2\nexit 97\n' > "${STUB_GH_DIR}/bin/jq"
    chmod +x "${STUB_GH_DIR}/bin/jq"

    R="${BATS_TEST_TMPDIR}/repo"
    git_init "${R}"
    mkdir -p "${R}/scripts" "${R}/.github"
    cp "${REPO_ROOT}/scripts/setup-github.sh" "${R}/scripts/"
    cp -r "${REPO_ROOT}/.github/rulesets" "${R}/.github/"
    : > "${R}/.agentic-template"
    cd "${R}" || return 1
}

# The fake: state in $HUB, one "<METHOD> <path>" line per API call in $CALLS. A line "<glob>|<message>"
# in $HUB/fail makes matching calls fail; $HUB/tamper is a jq filter applied to every stored ruleset.
fake_github() {
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
filter=.
out() { "${REAL_JQ}" -rc "${filter}"; }
if [ "$1 $2" = "repo view" ]; then
    echo "repo view token=${GH_TOKEN:-unset}" >> "${CALLS}"
    while [ "$#" -gt 0 ]; do [ "$1" != --jq ] || filter="$2"; shift; done
    out < "${HUB}/repo.json"
    exit
fi
[ "$1" = api ] || { echo "fake gh: $*" >&2; exit 99; }
shift
method=GET path="" input="" fields=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --method | -X) method="$2"; shift 2 ;;
        --jq | -q) filter="$2"; shift 2 ;;
        --input) input="$2"; shift 2 ;;
        -F | -f) fields+=("$2"); shift 2 ;;
        --paginate) shift ;;
        -*) echo "fake gh: unknown option $1" >&2; exit 99 ;;
        *) path="$1"; shift ;;
    esac
done
echo "${method} ${path}${fields[*]:+ ${fields[*]}}" >> "${CALLS}"
if [ -e "${HUB}/fail" ]; then
    while IFS='|' read -r glob message; do
        # shellcheck disable=SC2053 # a glob on purpose
        if [[ "${method} ${path}" == ${glob} ]]; then echo "gh: ${message}" >&2; exit 1; fi
    done < "${HUB}/fail"
fi
store() { "${REAL_JQ}" --argjson id "$1" '. + {id: $id, source_type: "Repository"}' "${input}" | "${REAL_JQ}" "$(cat "${HUB}/tamper" 2>/dev/null || echo .)" > "${HUB}/rulesets/$1.json"; }
case "${method} ${path}" in
    "GET user") echo '{"login":"octocat"}' | out ;;
    "GET repos/acme/widgets/rulesets?"*)
        [[ "${path}" == *includes_parents=false* ]] || echo '{"id":1,"name":"PRs for main","target":"branch"}' > "${HUB}/rulesets/1.json"
        "${REAL_JQ}" -s 'map({id, name, target})' /dev/null $(ls "${HUB}"/rulesets/*.json 2>/dev/null) | out ;;
    "GET repos/acme/widgets/rulesets/"*) out < "${HUB}/rulesets/${path##*/}.json" ;;
    "POST repos/acme/widgets/rulesets")
        id=$((500 + $(find "${HUB}/rulesets" -name '*.json' | wc -l)))
        store "${id}"
        out < "${HUB}/rulesets/${id}.json" ;;
    "PUT repos/acme/widgets/rulesets/"*)
        [ -e "${HUB}/rulesets/${path##*/}.json" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
        store "${path##*/}"
        out < "${HUB}/rulesets/${path##*/}.json" ;;
    "PATCH repos/acme/widgets")
        [ "${fields[*]}" = delete_branch_on_merge=true ] || exit 99
        "${REAL_JQ}" '.deleteBranchOnMerge = true' "${HUB}/repo.json" > "${HUB}/repo.new" && mv "${HUB}/repo.new" "${HUB}/repo.json"
        echo '{"delete_branch_on_merge":true}' | out ;;
    "GET repos/acme/widgets/commits/main/check-runs"*) out < "${HUB}/checks.json" ;;
    *) echo "fake gh: no route for ${method} ${path}" >&2; exit 99 ;;
esac
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
}

checks_on_main() {
    printf '%s\n' "$@" | "${REAL_JQ:-jq}" -R . | "${REAL_JQ:-jq}" -s '{check_runs: map({name: .})}' > "${HUB}/checks.json"
}

# ruleset <id> <name> <target> [<extra jq filter>]: one that already exists on the server.
ruleset() {
    "${REAL_JQ}" -n --argjson id "$1" --arg name "$2" --arg target "$3" \
        '{id: $id, name: $name, target: $target, enforcement: "active", bypass_actors: [], conditions: {}, rules: [{type: "deletion"}]}' \
        | "${REAL_JQ}" "${4:-.}" > "${HUB}/rulesets/$1.json"
}

run_setup() { bash scripts/setup-github.sh "$@"; }
writes() { grep -E '^(POST|PUT|PATCH|DELETE) ' "${CALLS}" || true; }
assert_no_writes() { [ -z "$(writes)" ] || fail "wrote:" "$(writes)"; }
# hub <file> <filter>: evaluate a filter on the server's state.
hub() { "${REAL_JQ}" -r "$2" "${HUB}/$1"; }
# The script's map: <file>|<name>|<target>
map_lines() { grep -E '^\.github/rulesets/[^|]+\|[^|]+\|(branch|tag)$' "${REPO_ROOT}/scripts/setup-github.sh"; }

# --- tracked files ---------------------------------------------------------------

@test "rulesets: the script's map and the tracked files match" {
    [ "$(map_lines | wc -l)" -eq 4 ]
    while IFS='|' read -r file name target; do
        "${REAL_JQ}" -e --arg n "${name}" --arg t "${target}" \
            '.name == $n and .target == $t and .enforcement == "active" and .bypass_actors == []' "${REPO_ROOT}/${file}" >/dev/null || fail "${file}"
    done < <(map_lines)
    [ "$(cd "${REPO_ROOT}" && printf '%s\n' .github/rulesets/* | sort)" = "$(map_lines | cut -d'|' -f1 | sort)" ]
}

@test "rulesets: main.json is 'PRs for main' with the rules that just publish verifies" {
    main="${REPO_ROOT}/.github/rulesets/main.json"
    [ "$("${REAL_JQ}" -r .name "${main}")" = "PRs for main" ]
    [ "$("${REAL_JQ}" -c .conditions.ref_name "${main}")" = '{"include":["refs/heads/main"],"exclude":[]}' ]
    [ "$("${REAL_JQ}" '.rules[] | select(.type == "pull_request") | .parameters.required_approving_review_count' "${main}")" = 0 ]
    rm "${STUB_GH_DIR}/bin/jq"
    stub_gh_setup # the plain stub again
    git remote add origin https://github.com/acme/widgets.git
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond 'api *rules/branches/main*' "$("${REAL_JQ}" -c .rules "${main}")"
    run bash -c 'set -euo pipefail; . "${REPO_ROOT}/scripts/agent-github.sh"; agh_verify_main_rules'
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "rulesets: every required check is a CI job, pinned to the GitHub Actions app" {
    contexts='.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]'
    for file in "${REPO_ROOT}"/.github/rulesets/*.json; do
        run "${REAL_JQ}" -r "${contexts} | select(.integration_id != 15368) | .context" "${file}"
        [ -z "${output}" ] || fail "${file}: not pinned: ${output}"
    done
    # Derived projects keep only ci.yml, so main.json may require only its jobs.
    while IFS= read -r name; do
        grep -Fxq "    name: ${name}" "${REPO_ROOT}/.github/workflows/ci.yml" || fail "no job in ci.yml: ${name}"
    done < <("${REAL_JQ}" -r "${contexts} | .context" "${REPO_ROOT}/.github/rulesets/main.json")
    while IFS= read -r name; do
        grep -Fxqr "    name: ${name}" "${REPO_ROOT}/.github/workflows/" || fail "no job: ${name}"
    done < <("${REAL_JQ}" -r "${contexts} | .context" "${REPO_ROOT}/.github/rulesets/template-main.json")
    [ "$("${REAL_JQ}" -r '[.rules[].type] | sort | join(",")' "${REPO_ROOT}/.github/rulesets/template-base-image-tags.json")" = "deletion,update" ]
    release="${REPO_ROOT}/.github/rulesets/template-release-tags.json"
    [ "$("${REAL_JQ}" -r '[.rules[].type] | sort | join(",")' "${release}")" = "deletion,update" ]
    [ "$("${REAL_JQ}" -c .conditions.ref_name "${release}")" = '{"include":["refs/tags/v*"],"exclude":[]}' ]
}

# --- applying --------------------------------------------------------------------

@test "setup: creates every ruleset, enables branch deletion and prints the token steps" {
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(grep -c 'created' <<<"${output}")" -eq 4 ] || fail "${output}"
    [ "$(writes | grep -c '^POST ')" -eq 4 ]
    [ "$(hub repo.json .deleteBranchOnMerge)" = true ]
    for f in main template-main template-base-image-tags template-release-tags; do
        want="$("${REAL_JQ}" -S . ".github/rulesets/${f}.json")"
        name="$("${REAL_JQ}" -r .name ".github/rulesets/${f}.json")"
        got="$("${REAL_JQ}" -S --arg n "${name}" 'select(.name == $n) | del(.id, .source_type)' "${HUB}"/rulesets/*.json)"
        [ "${got}" = "${want}" ] || fail "${f}: ${got}"
    done
    assert_output_contains "acme/widgets"
    assert_output_contains "octocat"
    for text in "https://github.com/settings/personal-access-tokens/new" "Contents" "Pull requests" "Actions" "Metadata" \
        "90 days" "GH_TOKEN=" "Workflows" "Administration"; do
        assert_output_contains "${text}"
    done
    assert_output_lacks "WARNING"
}

@test "setup: replaces an existing ruleset by id, and a second run creates nothing" {
    ruleset 42 "PRs for main" branch '.bypass_actors = [{"actor_id": 5}]'
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "applied 'PRs for main'"
    grep -qx 'PUT repos/acme/widgets/rulesets/42' "${CALLS}"
    [ "$(hub rulesets/42.json '.bypass_actors | length')" = 0 ]
    [ "$(find "${HUB}/rulesets" -name '*.json' | wc -l)" -eq 4 ]
    : > "${CALLS}"
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "created"
    [ "$(writes | grep -vc '^PUT ')" -eq 0 ] || fail "$(writes)"
    [ "$(find "${HUB}/rulesets" -name '*.json' | wc -l)" -eq 4 ]
}

@test "setup: rulesets with another name, another target or from the organization are untouched" {
    ruleset 7 "My own rules" branch
    ruleset 8 "PRs for main (old)" branch
    ruleset 9 "PRs for main" tag
    sum="$(cat "${HUB}"/rulesets/*.json | cksum)"
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(cat "${HUB}"/rulesets/[789].json | cksum)" = "${sum}" ]
    [ ! -e "${HUB}/rulesets/1.json" ] || fail "the organization's rulesets were listed"
    [ "$(writes | grep -c '^POST ')" -eq 4 ]
}

@test "setup: without .agentic-template only main.json is applied" {
    rm .agentic-template
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(find "${HUB}/rulesets" -name '*.json' | wc -l)" -eq 1 ]
    rm .github/rulesets/template-*.json # as init-project leaves it
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "setup: works from another directory" {
    cd /
    run bash "${R}/scripts/setup-github.sh"
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "setup: fails loudly if a ruleset reads back inactive or with bypass actors" {
    for tamper in '.enforcement = "disabled"' '.bypass_actors = [{"actor_id": 5}]' 'del(.bypass_actors)'; do
        rm -f "${HUB}"/rulesets/*.json
        printf '%s\n' "${tamper}" > "${HUB}/tamper"
        run run_setup
        [ "${status}" -eq 1 ] || fail "${tamper}: exit ${status}"
        assert_output_contains "PRs for main"
        assert_output_contains "bypass actors"
        assert_output_lacks "GH_TOKEN="
    done
}

@test "setup: warns about a required check that never reported on main" {
    checks_on_main "Workflow & Tooling Checks" "Completed tasks carry the approved tag (old)"
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(grep -c WARNING <<<"${output}")" -eq 2 ] || fail "${output}"
    assert_output_contains "'Completed tasks carry the approved tag'"
    assert_output_contains "'Base Image Pin & Version Checks'"
}

@test "setup: checks that cannot be read are a warning, not a failure" {
    printf 'GET *check-runs*|No commit found (HTTP 422)\n' > "${HUB}/fail"
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "WARNING"
}

@test "setup: never reads or passes on a token" {
    printf 'GH_TOKEN=tok-secret\n' > .env
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_lacks "tok-secret"
    run cat "${CALLS}"
    assert_output_contains "repo view token=unset"
}

# --- dry run ---------------------------------------------------------------------

@test "dry run: shows server and file, plans every action and writes nothing" {
    ruleset 42 "PRs for main" branch '.rules = [{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Typo check"}]}}]'
    run run_setup --dry-run
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_no_writes
    assert_output_contains "would apply 'PRs for main'"
    [ "$(grep -c "would create '" <<<"${output}")" -eq 3 ]
    assert_output_contains "delete_branch_on_merge"
    # The server's version and the file's.
    assert_output_contains '"context":"Typo check"'
    assert_output_contains '"Workflow & Tooling Checks"'
    # Warnings only for what exists on the server.
    [ "$(grep -c WARNING <<<"${output}")" -eq 1 ] || fail "${output}"
    assert_output_contains "'Typo check'"
}

# --- declared tier and merge gate -------------------------------------------------

# config <github section> [<gate paths>]: write .agenticwork.json as a formatted file.
config() {
    printf '{\n  "version": 1,\n  "pr": { "gate_paths": [%s] },\n  "github": %s\n}\n' "${2:-}" "$1" > .agenticwork.json
}
# The instructions are everything from "Next:" on.
instructions() { sed -n '/^Next:/,$p' <<<"${output}"; }

@test "settings: without the file, the section or a key, it is tier 2 with the gate human" {
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "github.tier 2, github.merge_gate human"
    want="$(instructions)"
    calls="$(cat "${CALLS}")"
    grep -q "Read and write" <<<"${want}" || fail "${output}"
    for section in none '{}' '{ "tier": 2 }' '{ "merge_gate": "human" }' '{ "tier": 2, "merge_gate": "human" }'; do
        if [ "${section}" = none ]; then printf '{ "version": 1 }\n' > .agenticwork.json; else config "${section}"; fi
        rm -f "${HUB}"/rulesets/*.json
        "${REAL_JQ}" '.deleteBranchOnMerge = false' "${HUB}/repo.json" > "${HUB}/repo.new" && mv "${HUB}/repo.new" "${HUB}/repo.json"
        : > "${CALLS}"
        run run_setup
        [ "${status}" -eq 0 ] || fail "${section}: ${output}"
        assert_output_contains "github.tier 2, github.merge_gate human"
        [ "$(instructions)" = "${want}" ] || fail "${section}: ${output}"
        [ "$(cat "${CALLS}")" = "${calls}" ] || fail "${section}: $(cat "${CALLS}")"
    done
}

@test "settings: tier 0 says to put no token into .env" {
    config '{ "tier": 0, "merge_gate": "human" }'
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(writes | grep -c '^POST ')" -eq 4 ]
    assert_output_contains "github.tier 0"
    assert_output_contains "no token into .env"
    for text in "personal-access-tokens" "GH_TOKEN=" "Contents" "Read and write"; do
        assert_output_lacks "${text}"
    done
}

@test "settings: tier 1 describes the read-only token" {
    config '{ "tier": 1 }'
    run run_setup
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(writes | grep -c '^POST ')" -eq 4 ]
    assert_output_contains "github.tier 1"
    for text in "personal-access-tokens/new" "there only acme/widgets" "90 days" "GH_TOKEN="; do
        assert_output_contains "${text}"
    done
    for permission in Contents "Pull requests" Actions; do
        grep -Eq "^ +${permission} +Read$" <<<"${output}" || fail "${permission}: ${output}"
    done
    assert_output_lacks "Read and write"
    assert_output_lacks "no token into .env"
}

@test "settings: a private repository without rulesets keeps the instructions of the declared tier" {
    "${REAL_JQ}" '.isPrivate = true' "${HUB}/repo.json" > "${HUB}/repo.new" && mv "${HUB}/repo.new" "${HUB}/repo.json"
    printf 'GET *rulesets[?]*|Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)\n' > "${HUB}/fail"
    config '{ "tier": 1 }'
    run run_setup
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "Upgrade to GitHub Pro"
    assert_output_contains "GH_TOKEN="
    assert_output_lacks "Read and write"
    assert_output_lacks "stays on Tier 0"
    config '{ "tier": 0 }'
    run run_setup
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "no token into .env"
    assert_output_lacks "GH_TOKEN="
}

@test "settings: the tier and the gate are printed before the first change, also in a dry run" {
    config '{ "tier": 1, "merge_gate": "human" }'
    printf 'POST *|Server Error (HTTP 502)\n' > "${HUB}/fail"
    run run_setup
    [ "${status}" -eq 1 ]
    assert_output_contains "github.tier 1, github.merge_gate human"
    assert_output_lacks "created"
    : > "${CALLS}"
    run run_setup --dry-run
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "github.tier 1, github.merge_gate human"
    assert_no_writes
}

@test "settings: an unsupported value or a repeated key stops it before any write" {
    while IFS='|' read -r key section; do
        config "${section}"
        run run_setup
        [ "${status}" -eq 1 ] || fail "${section}: exit ${status}" "${output}"
        grep -q "^ERROR: .*${key}" <<<"${output}" || fail "${section}: ${output}"
        assert_no_writes
    done <<'CASES'
github.tier|{ "tier": 3 }
github.tier|{ "tier": 10 }
github.tier|{ "tier": -1 }
github.tier|{ "tier": "2" }
github.tier|{ "tier": null }
github.tier|{ "tier": [2] }
github.tier|{ "tier": }
github.tier|{ "tier": 2, "tier": 2 }
github.tier|{ "tier": 0, "merge_gate": "human", "tier" : 2 }
github.merge_gate|{ "merge_gate": "agent" }
github.merge_gate|{ "merge_gate": "approval" }
github.merge_gate|{ "merge_gate": "Human" }
github.merge_gate|{ "merge_gate": "human " }
github.merge_gate|{ "merge_gate": human }
github.merge_gate|{ "merge_gate": "" }
github.merge_gate|{ "merge_gate": "human", "merge_gate": "human" }
CASES
}

@test "settings: any JSON layout works, and gate paths with the names of the keys are not keys" {
    paths='"tier", "merge_gate", "docs/tier"'
    for section in '{"tier":0,"merge_gate":"human"}' $'{\n    "tier" : 0 ,\n    "merge_gate" : "human"\n  }' \
        $'{\n    "merge_gate"\n:\n"human",\n    "tier"\n:\n0\n  }'; do
        for eol in lf crlf; do
            config "${section}" "${paths}"
            [ "${eol}" = lf ] || sed -i 's/$/\r/' .agenticwork.json
            run run_setup --dry-run
            [ "${status}" -eq 0 ] || fail "${eol} ${section}: ${output}"
            assert_output_contains "github.tier 0, github.merge_gate human"
            assert_output_lacks "jq called"
        done
    done
    # Only the paths, no keys: the defaults.
    printf '{ "pr": { "gate_paths": ["tier", "merge_gate"] } }\n' > .agenticwork.json
    run run_setup --dry-run
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "github.tier 2, github.merge_gate human"
}

@test "settings: a file that cannot be read is an error, not the defaults" {
    mkdir .agenticwork.json
    run run_setup
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains ".agenticwork.json"
    assert_no_writes
}

# --- refusals --------------------------------------------------------------------

@test "refuses inside the container, also as a dry run" {
    for arg in "" --dry-run; do
        # shellcheck disable=SC2086 # no argument on purpose
        AGENTIC_WORK_CONTAINER=1 run run_setup ${arg}
        [ "${status}" -eq 1 ]
        assert_output_contains "on the host"
    done
    [ ! -s "${CALLS}" ]
}

@test "refuses without admin rights and names the login" {
    for role in WRITE MAINTAIN READ ""; do
        "${REAL_JQ}" --arg r "${role}" '.viewerPermission = $r' "${HUB}/repo.json" > "${HUB}/repo.new"
        mv "${HUB}/repo.new" "${HUB}/repo.json"
        run run_setup
        [ "${status}" -eq 1 ] || fail "${role}: exit ${status}"
        assert_output_contains "octocat"
        assert_output_contains "admin"
    done
    assert_no_writes
}

@test "refuses without a gh login, or without gh" {
    printf 'GET user|To get started with GitHub CLI, please run: gh auth login\n' > "${HUB}/fail"
    run run_setup
    [ "${status}" -eq 1 ]
    assert_output_contains "gh auth login"
    assert_no_writes
    mkdir "${BATS_TEST_TMPDIR}/nogh"
    for tool in bash dirname git cat mktemp rm; do ln -s "$(command -v "${tool}")" "${BATS_TEST_TMPDIR}/nogh/"; done
    PATH="${BATS_TEST_TMPDIR}/nogh" run bash scripts/setup-github.sh
    [ "${status}" -eq 1 ]
    assert_output_contains "gh not found"
}

@test "refuses before any write when a ruleset file is missing" {
    rm .github/rulesets/template-main.json
    run run_setup
    [ "${status}" -eq 1 ]
    assert_output_contains "template-main.json"
    assert_no_writes
}

@test "private repository without rulesets: applies the setting, explains Tier 0 and exits 3" {
    "${REAL_JQ}" '.isPrivate = true' "${HUB}/repo.json" > "${HUB}/repo.new" && mv "${HUB}/repo.new" "${HUB}/repo.json"
    # The plan can refuse the list, or only the write.
    for call in 'GET *rulesets[?]*' 'POST *rulesets'; do
        printf '%s|Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)\n' "${call}" > "${HUB}/fail"
        "${REAL_JQ}" '.deleteBranchOnMerge = false' "${HUB}/repo.json" > "${HUB}/repo.new" && mv "${HUB}/repo.new" "${HUB}/repo.json"
        run run_setup
        [ "${status}" -eq 3 ] || fail "${call}: exit ${status}" "${output}"
        assert_output_contains "Tier 0"
        assert_output_contains "Upgrade to GitHub Pro"
        assert_output_lacks "GH_TOKEN="
        [ "$(hub repo.json .deleteBranchOnMerge)" = true ]
    done
    : > "${CALLS}"
    run run_setup --dry-run
    [ "${status}" -eq 0 ] || [ "${status}" -eq 3 ]
    assert_no_writes
}

@test "a 403 for another reason is an error and not 'no rulesets'" {
    "${REAL_JQ}" '.isPrivate = true' "${HUB}/repo.json" > "${HUB}/repo.new" && mv "${HUB}/repo.new" "${HUB}/repo.json"
    printf 'POST *|Resource not accessible by personal access token (HTTP 403)\n' > "${HUB}/fail"
    run run_setup
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "Administration"
    assert_output_lacks "Tier 0"
    printf 'GET *rulesets[?]*|API rate limit exceeded (HTTP 403)\n' > "${HUB}/fail"
    run run_setup
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains "rate limit"
}

@test "other API failures stop it with GitHub's message" {
    for call in 'GET *rulesets[?]*' 'POST *' 'GET *rulesets/5*' 'PATCH *'; do
        printf '%s|Server Error (HTTP 502)\n' "${call}" > "${HUB}/fail"
        rm -f "${HUB}"/rulesets/*.json
        run run_setup
        [ "${status}" -eq 1 ] || fail "${call}: exit ${status}"
        assert_output_contains "HTTP 502"
        assert_output_lacks "GH_TOKEN="
    done
}

@test "usage: unknown arguments fail before anything is called" {
    for args in "--force" "--dry-run x" "-n"; do
        # shellcheck disable=SC2086 # split on purpose
        run run_setup ${args}
        [ "${status}" -eq 1 ] || fail "'${args}'"
        assert_output_contains "usage"
    done
    [ ! -s "${CALLS}" ]
}

@test "just recipe: passes arguments and exit codes through" {
    command -v just >/dev/null || skip "just not installed"
    cp "${REPO_ROOT}/justfile" .
    run just setup-github --dry-run
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "would create"
    assert_no_writes
    run just setup-github --nope
    [ "${status}" -eq 1 ]
    run just setup-github
    [ "${status}" -eq 0 ] || fail "${output}"
    AGENTIC_WORK_CONTAINER=1 run just setup-github
    [ "${status}" -eq 1 ]
}
