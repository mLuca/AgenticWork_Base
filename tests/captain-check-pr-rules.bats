#!/usr/bin/env bats
# scripts/captain.sh check-pr: the required checks, main, the merge method and the gate changes (spec 0004 §4.5; ADR-0015)
# bats file_tags=slow

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load captain-helper
    captain_setup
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
