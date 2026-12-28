#!/usr/bin/env bats
# `just check-docs-drift` (tpl-042): the ADR index, the ADR statuses and the ADR range in README.md
# must match the files in docs/adr/, and a Proposed ADR must not outlive the task or spec it waits for.

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    mkdir -p docs/adr docs/specs tasks/template-repo-task
    # shellcheck disable=SC2016 # literal Markdown backticks
    printf 'See docs/adr/ (`ADR-0001` … `ADR-0002`).\n' > README.md
    printf '# ADR-NNNN\n\n* **Status:** Proposed | Accepted\n' > docs/adr/0000-template.md
    adr 0001-first "Accepted (partially superseded by ADR-0002)"
    adr 0002-second "Accepted"
    index "0001-first.md Accepted" "0002-second.md Accepted (a different note)"
}

drift() {
    just --justfile "${REPO_ROOT}/justfile" --working-directory "${PWD}" check-docs-drift
}

# adr <name without .md> <status line text>
adr() {
    printf '# ADR-%s: Title\n\n* **Status:** %s\n* **Date:** 2026-12-28\n' "${1%%-*}" "$2" > "docs/adr/$1.md"
}

# index "<file> <status text>"...: rewrites the index with exactly these entries
index() {
    local entry
    # shellcheck disable=SC2016 # literal Markdown backticks
    printf '# ADRs\n\n* Filename: `NNNN-title.md` (e.g., `0009-example.md`)\n\n## Index\n\n' > docs/adr/README.md
    for entry in "$@"; do
        printf '* [%s](./%s) — %s\n' "${entry%% *}" "${entry%% *}" "${entry#* }" >> docs/adr/README.md
    done
}

# proposed <text in parentheses>: ADR-0002 is Proposed in both places
proposed() {
    adr 0002-second "Proposed ($1)"
    index "0001-first.md Accepted" "0002-second.md Proposed"
}

# task <id> <status>
task() {
    printf -- '---\nid: "%s"\ntitle: "T"\nstatus: %s\n---\n\nstatus: pending\n' "$1" "$2" > "tasks/template-repo-task/$1-some-title.md"
}

# spec <number> <status line text>
spec() {
    printf '# Spec %s\n\n* **Status:** %s\n' "$1" "$2" > "docs/specs/$1-feature.md"
}

@test "passes when index, statuses and README range match; notes in parentheses may differ" {
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "ADR-0002"
}

@test "fails when an ADR is missing from the index" {
    index "0001-first.md Accepted"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/README.md does not list 0002-second.md"
    assert_output_contains "add"
}

@test "fails when an ADR is in the index twice" {
    index "0001-first.md Accepted" "0002-second.md Accepted" "0002-second.md Accepted"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/README.md lists 0002-second.md 2 times"
}

@test "fails when an index entry has no file" {
    index "0001-first.md Accepted" "0002-second.md Accepted" "0003-gone.md Accepted"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/README.md lists 0003-gone.md"
    assert_output_contains "does not exist"
}

@test "fails when the status keyword differs between the index and the ADR" {
    index "0001-first.md Accepted" "0002-second.md Proposed"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/README.md says 'Proposed' for 0002-second.md"
    assert_output_contains "docs/adr/0002-second.md says 'Accepted'"
}

@test "fails when an ADR has no known status keyword" {
    adr 0002-second "Draft"
    index "0001-first.md Accepted" "0002-second.md Draft"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/0002-second.md"
    assert_output_contains "Proposed, Accepted, Deprecated or Superseded"
}

@test "accepts Deprecated and Superseded by" {
    adr 0001-first "Superseded by ADR-0002"
    adr 0002-second "Deprecated"
    index "0001-first.md Superseded by 0002" "0002-second.md Deprecated"
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "accepts a Proposed ADR while its task is pending or its spec is a draft" {
    # shellcheck disable=SC2016 # literal Markdown backticks
    proposed 'accepted when task `tpl-009` merges and the human approves `docs/specs/0007-feature.md`'
    task tpl-009 pending
    spec 0007 "Draft"
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "accepts a Proposed ADR that names neither a task nor a spec" {
    proposed "amends ADR-0001"
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "fails when a Proposed ADR names a task that is no longer pending" {
    local state
    # shellcheck disable=SC2016 # literal Markdown backticks
    proposed 'accepted when task `tpl-009` merges'
    for state in in-progress in-review completed; do
        task tpl-009 "${state}"
        run drift
        [ "${status}" -ne 0 ] || fail "accepted a Proposed ADR with a task that is ${state}"
        assert_output_contains "docs/adr/0002-second.md is still Proposed, but tpl-009 is '${state}'"
        assert_output_contains "docs/adr/README.md"
    done
}

@test "checks every task that a Proposed ADR names" {
    proposed "accepted when tpl-008 and tpl-009 merge"
    task tpl-008 pending
    task tpl-009 completed
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "tpl-009 is 'completed'"
    assert_output_lacks "tpl-008"
}

@test "fails when a Proposed ADR names an Approved or Implemented spec, by path or by number" {
    local state name
    for name in 'docs/specs/0007-feature.md' 'spec 0007'; do
        proposed "accepted when the human approves ${name}"
        for state in Approved Implemented; do
            spec 0007 "${state} (2026-12-27); not implemented yet"
            run drift
            [ "${status}" -ne 0 ] || fail "accepted a Proposed ADR with ${name} ${state}"
            assert_output_contains "docs/adr/0002-second.md is still Proposed, but docs/specs/0007-feature.md is '${state}'"
        done
    done
}

@test "fails when a Proposed ADR names a task or spec that does not exist" {
    proposed "accepted when tpl-099 merges"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/0002-second.md names tpl-099"
    proposed "accepted when the human approves docs/specs/0099-gone.md"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "docs/adr/0002-second.md names spec 0099"
}

@test "ignores the task and spec states of an Accepted ADR" {
    adr 0002-second "Accepted (2026-12-28, with task tpl-009 and docs/specs/0007-feature.md)"
    task tpl-009 completed
    spec 0007 "Approved"
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "fails when the ADR range in README.md does not end at the newest ADR" {
    adr 0003-third "Accepted"
    index "0001-first.md Accepted" "0002-second.md Accepted" "0003-third.md Accepted"
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "README.md:1: the ADR range ends at ADR-0002"
    assert_output_contains "ADR-0003"
}

@test "fails when README.md has no ADR range" {
    printf 'See ADR-0002.\n' > README.md
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "README.md has no ADR range"
}

@test "reports every problem in one run" {
    index "0001-first.md Proposed" "0003-gone.md Accepted"
    printf 'ADR-0001 … ADR-0001\n' > README.md
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "for 0001-first.md"
    assert_output_contains "0002-second.md"
    assert_output_contains "0003-gone.md"
    assert_output_contains "README.md:1:"
}

@test "check-template runs the docs drift check" {
    cd "${REPO_ROOT}"
    run just --show check-template
    [ "${status}" -eq 0 ]
    assert_output_contains "check-docs-drift"
}

# template-ci.yml runs the bats suite but not `check-template`, so this test is the check in CI.
@test "the real ADRs, index and README.md match" {
    cd "${REPO_ROOT}"
    run just check-docs-drift
    [ "${status}" -eq 0 ] || fail "${output}"
}
