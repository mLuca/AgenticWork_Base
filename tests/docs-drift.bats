#!/usr/bin/env bats
# `just check-docs-drift` (tpl-042): the ADR index, the ADR statuses and the ADR range in README.md
# must match the files in docs/adr/, and a Proposed ADR must not outlive the task or spec it waits for.
# The settings table in README.md must match the rules of scripts/agent-config.sh (tpl-049).

setup() {
    load test_helper
    cd "${BATS_TEST_TMPDIR}" || return 1
    mkdir -p docs/adr docs/specs scripts tasks/template-repo-task
    reader
    # shellcheck disable=SC2016 # literal Markdown backticks
    readme 'See docs/adr/ (`ADR-0001` … `ADR-0002`).'
    printf '# ADR-NNNN\n\n* **Status:** Proposed | Accepted\n' > docs/adr/0000-template.md
    adr 0001-first "Accepted (partially superseded by ADR-0002)"
    adr 0002-second "Accepted"
    index "0001-first.md Accepted" "0002-second.md Accepted (a different note)"
}

drift() {
    just --justfile "${REPO_ROOT}/justfile" --working-directory "${PWD}" check-docs-drift
}

# reader: a settings reader with one rule per kind of value, so these tests don't depend on the real defaults
reader() {
    cat > scripts/agent-config.sh <<'EOF'
_AGC_JQ='
def rules:
  ["one", "two"] as $clis | [
    {path: ["version"],         type: "integer", min: 1, max: 1, default: 1},
    {path: ["agents", "first"], type: "choice",  choices: $clis, default: "one"},
    {path: ["agents", "other"], type: "choice",  choices: $clis, default: "two"},
    {path: ["pr", "limit"],     type: "integer", min: 1, max: 5, default: 2},
    {path: ["pr", "ready"],     type: "boolean",                 default: true},
    {path: ["pr", "paths"],     type: "paths",                   default: []}
  ];
'
EOF
}

# readme <first line>: README.md with this first line and a settings table that matches reader()
readme() {
    printf '%s\n' "$1" > README.md
    cat >> README.md <<'EOF'

| `not.a.setting` | a table of another section | `0` | |

## Project Settings (`.agenticwork.json`)

Every key is optional.

| Key | Values | Default | Used by |
| :--- | :--- | :--- | :--- |
| `version` | `1` | `1` | Format of the file |
| `agents.first` | `one`, `two` | `one` | `just a` |
| `agents.other` | the same | `two` | `just a` |
| `pr.limit` | 1 to 5 | `2` | `just b` |
| `pr.ready` | `true`, `false` | `true` | `just c` |
| `pr.paths` | list of files | `[]` | `just d` |

* **Precedence:** a note after the table.

## Daily Workflow

| `also.not.a.setting` | a table of another section | `0` | |
EOF
}

# edit <file> <sed script>: change the file, and fail if the script changed nothing
edit() {
    cp "$1" before
    sed -i "$2" "$1"
    ! cmp -s before "$1" || fail "sed changed nothing in $1: $2"
}

# assert_only_error <text>...: the check failed with exactly one error, which contains every text
assert_only_error() {
    local text
    [ "${status}" -ne 0 ] || fail "expected a failure" "${output}"
    [ "$(grep -c '^ERROR' <<< "${output}")" -eq 1 ] || fail "expected exactly one error:" "${output}"
    for text in "$@"; do assert_output_contains "${text}"; done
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
    readme 'See ADR-0002.'
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "README.md has no ADR range"
}

@test "reports every problem in one run" {
    index "0001-first.md Proposed" "0003-gone.md Accepted"
    readme 'ADR-0001 … ADR-0001'
    edit README.md '/^| `pr.limit`/d'
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "for 0001-first.md"
    assert_output_contains "0002-second.md"
    assert_output_contains "0003-gone.md"
    assert_output_contains "README.md:1:"
    assert_output_contains "pr.limit"
}

@test "settings: fails when a key of the reader has no row" {
    edit README.md '/^| `pr.limit`/d'
    run drift
    assert_only_error "README.md" "no row for 'pr.limit'" "1 to 5" "'2'" "scripts/agent-config.sh"
}

@test "settings: fails when a row has no key in the reader" {
    edit README.md 's/^| `pr.paths`.*/&\n| `pr.gone` | 1 to 3 | `1` | `just e` |/'
    run drift
    assert_only_error "README.md:17:" "'pr.gone'" "scripts/agent-config.sh"
}

@test "settings: fails when a key has two rows" {
    edit README.md 's/^| `pr.limit`.*/&\n&/'
    run drift
    assert_only_error "README.md" "'pr.limit' 2 times"
}

@test "settings: fails when a default differs, for every type" {
    local row
    for row in 'version|1|7' 'agents.first|one|two' 'pr.limit|2|3' 'pr.ready|true|false' 'pr.paths|\[\]|["docs"]'; do
        IFS='|' read -r key old new <<< "${row}"
        readme 'ADR-0001 … ADR-0002'
        edit README.md "/^| \`${key}\`/s/\`${old}\` | \([^|]*\) |\$/\`${new}\` | \1 |/"
        run drift
        assert_only_error "README.md:" "'${key}'" "the default '${new}'" "scripts/agent-config.sh says '${old//\\/}'"
    done
}

@test "settings: fails when an integer range differs" {
    edit README.md '/^| `pr.limit`/s/1 to 5/1 to 9/'
    run drift
    assert_only_error "README.md:14:" "'pr.limit'" "the values '1 to 9'" "scripts/agent-config.sh says '1 to 5'"
}

@test "settings: an integer with one allowed value is that value, not a range" {
    edit README.md '/^| `version`/s/| `1` | `1` |/| 1 to 1 | `1` |/'
    run drift
    assert_only_error "'version'" "the values '1 to 1'" "scripts/agent-config.sh says '1'"
}

@test "settings: fails when the list of CLIs differs" {
    edit README.md '/^| `agents.other`/s/the same/`one`/'
    run drift
    assert_only_error "README.md:13:" "'agents.other'" "the values 'one'" "scripts/agent-config.sh says 'one, two'"
}

@test "settings: 'the same' stands for the values of the row above" {
    edit README.md '/^| `pr.limit`/s/1 to 5/the same/'
    run drift
    assert_only_error "'pr.limit'" "the values 'one, two'" "scripts/agent-config.sh says '1 to 5'"
}

@test "settings: values described in words are not compared" {
    edit README.md '/^| `pr.ready`/s/`true`, `false`/yes \\| no/'
    edit README.md '/^| `pr.paths`/s/list of files/any files/'
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
}

@test "settings: fails when README.md has no settings section" {
    edit README.md 's/^## Project Settings.*/## Configuration/'
    run drift
    assert_only_error "README.md" "## Project Settings"
}

@test "settings: fails when the table is empty or missing" {
    edit README.md '/^## Project/,/^## Daily/{/^| `/d}'
    run drift
    assert_only_error "README.md" "## Project Settings"
    edit README.md '/^## Project/,/^## Daily/{/^|/d}'
    run drift
    assert_only_error "README.md" "## Project Settings"
}

@test "settings: fails when the rules can't be read from the reader" {
    printf 'OTHER=1\n' > scripts/agent-config.sh
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "could not compare"
    assert_output_contains "scripts/agent-config.sh"
    rm scripts/agent-config.sh
    run drift
    [ "${status}" -ne 0 ]
    assert_output_contains "scripts/agent-config.sh not found"
}

@test "settings: a key added only to a copy of the real reader fails" {
    cp "${REPO_ROOT}/scripts/agent-config.sh" scripts/agent-config.sh
    { printf 'ADR-0001 … ADR-0002\n\n'; sed -n '/^## Project Settings/,/^---$/p' "${REPO_ROOT}/README.md"; } > README.md
    run drift
    [ "${status}" -eq 0 ] || fail "${output}"
    edit scripts/agent-config.sh 's/^ *{path: \["version"\].*/&\n    {path: ["new", "key"], type: "integer", min: 3, max: 4, default: 3},/'
    run drift
    assert_only_error "no row for 'new.key'" "3 to 4"
}

@test "check-template runs the docs drift check" {
    cd "${REPO_ROOT}"
    run just --show check-template
    [ "${status}" -eq 0 ]
    assert_output_contains "check-docs-drift"
}

# template-ci.yml runs the bats suite but not `check-template`, so this test is the check in CI.
@test "the real ADRs, index, README.md and settings reader match" {
    cd "${REPO_ROOT}"
    run just check-docs-drift
    [ "${status}" -eq 0 ] || fail "${output}"
}
