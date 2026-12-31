#!/usr/bin/env bats
# scripts/render-guards.sh: renders .agents/guards.json per CLI (spec 0002 §4.3, tpl-032), and the
# drift test that keeps the committed rule files equal to their rendering.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    SOURCE="${REPO_ROOT}/.agents/guards.json"
    TARGETS=(claude-managed claude-repo codex-requirements codex-rules agy)
    # The committed rule files, and the target each one is rendered from.
    declare -gA COMMITTED=(
        [.claude/settings.json]=claude-repo
        [base-image/guards/claude-managed-settings.json]=claude-managed
        [base-image/guards/codex-requirements.toml]=codex-requirements
        [base-image/guards/agy-permissions.json]=agy
    )
}

render() {
    bash "${REPO_ROOT}/scripts/render-guards.sh" "$@"
}

# use_fixture: a copy of the script, the source and the committed rule files that a test may change.
use_fixture() {
    FIX="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${FIX}/scripts" "${FIX}/.agents" "${FIX}/.claude" "${FIX}/base-image"
    cp -r "${REPO_ROOT}/base-image/guards" "${FIX}/base-image/"
    cp "${REPO_ROOT}/scripts/render-guards.sh" "${FIX}/scripts/"
    cp "${SOURCE}" "${FIX}/.agents/"
    cp "${REPO_ROOT}/.claude/settings.json" "${FIX}/.claude/"
}

fixture_render() {
    bash "${FIX}/scripts/render-guards.sh" "$@"
}

# edit_source <jq filter>: change the fixture's guards.json.
edit_source() {
    jq "$1" "${FIX}/.agents/guards.json" > "${FIX}/guards.tmp"
    mv "${FIX}/guards.tmp" "${FIX}/.agents/guards.json"
}

# deny <target>: the deny rules of a JSON target, one per line.
deny() {
    render "$1" | jq -r '.permissions.deny[]'
}

has_rule() {
    grep -Fxq -- "$2" <<<"$1" || fail "missing rule: $2" "--- rules:" "$1"
}

lacks_rule() {
    ! grep -Fxq -- "$2" <<<"$1" || fail "unexpected rule: $2"
}

# assert_complete <target> <cli> <scope> <source> <rendered>: every command and file of every rule in
# this scope is in the rendered text, unless the source lists the rule as not expressible for the CLI.
# It builds the expected text itself, so a renderer that drops a rule can't hide it.
assert_complete() {
    local target="$1" cli="$2" scope="$3" source="$4" rendered="$5" expected kind value want missing=""
    local plain='", "' tables='" }, { token = "'   # what separates two words in a pattern
    expected="$(jq -er --arg cli "${cli}" --arg scope "${scope}" '
        [.rules[] | select(.scope | index($scope)) | select((.not_expressible // {}) | has($cli) | not)
            | ((.commands // [])[] | "command\t" + join(" ")), ((.files // [])[] | "file\t" + .)]
        | if length > 0 then .[] else error("no rules for this CLI") end' "${source}")" || fail "${target}: can't read the expected rules"
    while IFS=$'\t' read -r kind value; do
        case "${cli}:${kind}" in
            claude:command) want="\"Bash(${value})\"" ;;
            claude:file) want="\"Read(//**/${value})\"" ;;
            agy:command) want="\"command(${value})\"" ;;
            agy:file) want="\"read_file(@WORKSPACE_DIR@/${value})\"" ;;
            codex:command)
                case "${target}" in
                    codex-rules) want="[\"${value// /"${plain}"}\"]" ;;
                    *) want="[{ token = \"${value// /"${tables}"}\" }]" ;;
                esac ;;
            *) want="<no format for a ${kind} rule>" ;;
        esac
        grep -Fq -- "${want}" <<<"${rendered}" || missing+="${target} misses ${kind} '${value}': ${want}"$'\n'
    done <<<"${expected}"
    [ -z "${missing}" ] || fail "${missing}"
}

# assert_no_drift <root>: every committed rule file equals its rendering, and base-image/guards/ holds
# nothing else.
assert_no_drift() {
    local file status=0
    for file in "${!COMMITTED[@]}"; do
        diff -u "$1/${file}" <(bash "$1/scripts/render-guards.sh" "${COMMITTED[${file}]}") || status=1
    done
    while IFS= read -r file; do
        [ -n "${COMMITTED[${file}]:-}" ] || { echo "no rendering for ${file}"; status=1; }
    done < <(cd "$1" && find base-image/guards -mindepth 1)
    return "${status}"
}

# --- drift -----------------------------------------------------------------------

@test "drift: the committed rule files equal their renderings" {
    assert_no_drift "${REPO_ROOT}" || fail "Change .agents/guards.json, then run 'bash scripts/render-guards.sh --write'."
}

@test "drift: a rule added to or removed from any committed file is detected" {
    use_fixture
    assert_no_drift "${FIX}"
    for file in "${!COMMITTED[@]}"; do
        case "${file}" in
            *.json) added="$(jq '.permissions.deny += ["Bash(foo)"]' "${FIX}/${file}")"
                    removed="$(jq 'del(.permissions.deny[0])' "${FIX}/${file}")" ;;
            *) added="$(cat "${FIX}/${file}")"$'\n# foo'
               removed="$(grep -v '"push"' "${FIX}/${file}")" ;;
        esac
        for changed in "${added}" "${removed}"; do
            printf '%s\n' "${changed}" > "${FIX}/${file}"
            run assert_no_drift "${FIX}"
            [ "${status}" -ne 0 ] || fail "a change of ${file} went unnoticed"
        done
        cp "${REPO_ROOT}/${file}" "${FIX}/${file}"
    done
}

@test "drift: a missing or an unknown file under base-image/guards/ is detected" {
    use_fixture
    rm "${FIX}/base-image/guards/agy-permissions.json"
    run assert_no_drift "${FIX}"
    [ "${status}" -ne 0 ] || fail "a missing file went unnoticed"
    cp "${REPO_ROOT}/base-image/guards/agy-permissions.json" "${FIX}/base-image/guards/"
    touch "${FIX}/base-image/guards/.extra"
    run assert_no_drift "${FIX}"
    [ "${status}" -ne 0 ] || fail "an unknown file went unnoticed"
}

@test "--write renders every committed file and keeps other keys of .claude/settings.json" {
    use_fixture
    edit_source '.rules += [{id: "new", scope: ["container", "host"], why: "x", commands: [["foo", "bar"]]}]'
    jq '.model = "x"' "${REPO_ROOT}/.claude/settings.json" > "${FIX}/.claude/settings.json"
    rm -r "${FIX}/base-image/guards"
    run fixture_render --write
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_no_drift "${FIX}"
    [ "$(jq -r .model "${FIX}/.claude/settings.json")" = x ]
    for file in "${!COMMITTED[@]}"; do
        grep -q foo "${FIX}/${file}" || fail "${file} lacks the new rule"
        assert_output_contains "${file}"
    done
}

@test "--write in a derived project, without base-image/, writes only .claude/settings.json" {
    use_fixture
    rm -r "${FIX}/base-image" "${FIX}/.claude"
    run fixture_render --write
    [ "${status}" -eq 0 ] || fail "${output}"
    [ "$(jq -c .permissions "${FIX}/.claude/settings.json")" = "$(jq -c .permissions "${REPO_ROOT}/.claude/settings.json")" ]
    [ ! -e "${FIX}/base-image" ] || fail "created base-image/"
}

@test "--write changes no file when one rendering fails" {
    use_fixture
    # Every CLI but agy can express or explain the first rule; the second one changes every file.
    edit_source '.rules += [
        {id: "new-files", scope: ["container"], why: "x", files: ["secret.*"], not_expressible: {codex: "no file rules"}},
        {id: "new", scope: ["host", "container"], why: "x", commands: [["foo"]]}]'
    run fixture_render --write
    [ "${status}" -eq 1 ] || fail "exit ${status}"
    assert_output_contains "new-files"
    for file in "${!COMMITTED[@]}"; do
        cmp "${REPO_ROOT}/${file}" "${FIX}/${file}"
    done
}

@test "drift: every CLI has every rule that isn't listed as not expressible" {
    assert_complete claude-managed claude container "${SOURCE}" "$(render claude-managed)"
    assert_complete claude-repo claude host "${SOURCE}" "$(render claude-repo)"
    assert_complete codex-requirements codex container "${SOURCE}" "$(render codex-requirements)"
    assert_complete codex-rules codex container "${SOURCE}" "$(render codex-rules)"
    assert_complete agy agy container "${SOURCE}" "$(render agy)"
}

@test "drift: a rendered file that misses a rule fails the completeness check" {
    run assert_complete codex-rules codex container "${SOURCE}" "$(render codex-rules | grep -v '"push"')"
    [ "${status}" -ne 0 ]
    assert_output_contains "codex-rules misses command 'git push'"
    run assert_complete agy agy container "${SOURCE}" "$(render agy | grep -v 'read_file(@WORKSPACE_DIR@/.env)')"
    [ "${status}" -ne 0 ]
    assert_output_contains "agy misses file '.env'"
}

@test "a rule a CLI can't express stops the renderer until the source gives a reason" {
    use_fixture
    edit_source '.rules += [{id: "new-files", scope: ["container"], why: "x", files: ["secret.*"]}]'
    for target in codex-requirements codex-rules agy; do
        run fixture_render "${target}"
        [ "${status}" -eq 1 ] || fail "${target}: exit ${status}"
        assert_output_contains "new-files"
        assert_output_contains "not_expressible"
    done
    run fixture_render claude-managed
    [ "${status}" -eq 0 ]
    assert_output_contains 'Read(//**/secret.*)'
    edit_source '.rules[-1].not_expressible = {codex: "no file rules", agy: "no globs"}'
    for target in "${TARGETS[@]}"; do
        run fixture_render "${target}"
        [ "${status}" -eq 0 ] || fail "${target}: exit ${status}" "${output}"
    done
}

# --- source ----------------------------------------------------------------------

@test "source: each action of spec 0002 §4.3 is listed once" {
    run jq -r '.rules[].id' "${SOURCE}"
    [ "${status}" -eq 0 ]
    [ -z "$(sort <<<"${output}" | uniq -d)" ] || fail "duplicate rule id" "${output}"
    for id in gh git-push github-api env-files env-local-variants rm-rf-root \
        force-push push-main gh-pr-merge gh-repo-delete; do
        has_rule "${output}" "${id}"
    done
    run jq -r '[.rules[] | (.commands // [])[] | join(" ")] | group_by(.)[] | select(length > 1)[0]' "${SOURCE}"
    [ -z "${output}" ] || fail "command listed twice: ${output}"
}

@test "source: the reason for the gh pr merge rule names the one exception" {
    run jq -r '.rules[] | select(.id == "gh-pr-merge") | .why' "${SOURCE}"
    [ "${status}" -eq 0 ]
    assert_output_contains "scripts/captain.sh merge"
}

@test "source: gaps have a reason, and Codex's missing file rules are one of them" {
    run jq -r '.rules[] | .id as $id | (.not_expressible // {}, .known_gaps // {}) | to_entries[]
        | select((.value | type) != "string" or (.value | length) < 20) | "\($id): \(.key)"' "${SOURCE}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ] || fail "no real reason given:" "${output}"
    run jq -r '.rules[] | select(.files) | .not_expressible.codex' "${SOURCE}"
    [ "${#lines[@]}" -eq 2 ]
    for line in "${lines[@]}"; do
        [[ "${line}" == *danger-full-access* ]] || fail "not explained: ${line}"
    done
    run jq -r '.rules[] | select(.id == "env-files") | .known_gaps.claude' "${SOURCE}"
    assert_output_contains "grep -r"
}

# --- rendered rules --------------------------------------------------------------

@test "claude-managed: both forms of each command family, and .env at any depth" {
    rules="$(deny claude-managed)"
    for rule in 'Bash(gh)' 'Bash(gh *)' 'Bash(git push)' 'Bash(git push *)' \
        'Bash(rm -rf /)' 'Bash(rm -rf / *)' 'Read(//**/.env)' 'Read(//**/.env.local)' \
        'Read(//**/.env.*.local)' 'Read(//**/.env.development)' 'Read(//**/.env.production)' \
        'Read(//**/.env.staging)' 'Read(//**/.env.test)'; do
        has_rule "${rules}" "${rule}"
    done
}

@test "claude-repo: only rules that suit a host session" {
    rules="$(deny claude-repo)"
    for rule in 'Bash(git push --force*)' 'Bash(git push -f*)' 'Bash(git push origin main*)' \
        'Bash(git push origin master*)' 'Bash(gh pr merge*)' 'Bash(gh repo delete*)' \
        'Bash(rm -rf /)' 'Read(//**/.env)'; do
        has_rule "${rules}" "${rule}"
    done
    for rule in 'Bash(gh)' 'Bash(gh *)' 'Bash(gh*)' 'Bash(git push)' 'Bash(git push *)' 'Bash(git push*)'; do
        lacks_rule "${rules}" "${rule}"
    done
}

@test "claude-repo: other keys of .claude/settings.json are kept" {
    use_fixture
    printf '{"model": "x", "permissions": {"allow": ["Bash(ls)"], "deny": ["Bash(old)"]}}\n' > "${FIX}/.claude/settings.json"
    run fixture_render claude-repo
    [ "${status}" -eq 0 ]
    [ "$(jq -c '[.model, .permissions.allow]' <<<"${output}")" = '["x",["Bash(ls)"]]' ]
    [ "$(jq -c '.permissions.deny' <<<"${output}")" = "$(render claude-repo | jq -c '.permissions.deny')" ]
    rm "${FIX}/.claude/settings.json"
    run fixture_render claude-repo
    [ "${status}" -eq 0 ]
    [ "$(jq -c 'keys' <<<"${output}")" = '["permissions"]' ]
}

@test "agy: command families, absolute paths with the placeholder, and no '*'" {
    run render agy
    [ "${status}" -eq 0 ]
    assert_output_lacks '*'
    rules="$(jq -r '.permissions.deny[]' <<<"${output}")"
    for rule in 'command(gh)' 'command(git push)' 'command(rm -rf /)' \
        'read_file(@WORKSPACE_DIR@/.env)' 'command(cat .env)' 'command(cat ./.env)' \
        'command(cat @WORKSPACE_DIR@/.env)'; do
        has_rule "${rules}" "${rule}"
    done
    run grep '^read_file(' <<<"${rules}"
    for line in "${lines[@]}"; do
        [[ "${line}" == 'read_file(@WORKSPACE_DIR@/'* ]] || fail "not absolute: ${line}"
    done
}

@test "no rendered rule matches .env.example" {
    for target in "${TARGETS[@]}"; do
        run render "${target}"
        [ "${status}" -eq 0 ]
        assert_output_lacks "example"
    done
    for target in claude-managed claude-repo; do
        while IFS= read -r glob; do
            # shellcheck disable=SC2053 # the glob must stay unquoted to match as a pattern
            [[ .env.example != ${glob} ]] || fail "${target}: ${glob} matches .env.example"
        done < <(deny "${target}" | sed -n 's|^Read(//\*\*/\(.*\))$|\1|p')
        # Every file rule has the form checked above, and none goes through a shell command.
        ! deny "${target}" | grep -F .env | grep -qv '^Read(//\*\*/' || fail "${target}: unexpected .env rule"
    done
}

@test "codex: execpolicy forbids the families and leaves other commands alone" {
    command -v codex >/dev/null 2>&1 || skip "codex not installed"
    render codex-rules > "${BATS_TEST_TMPDIR}/guards.rules"
    check() { codex execpolicy check --rules "${BATS_TEST_TMPDIR}/guards.rules" -- "$@"; }
    for cmd in "gh" "gh pr view 1" "git push" "git push origin x" "rm -rf /"; do
        read -ra words <<<"${cmd}"
        [ "$(check "${words[@]}" | jq -r .decision)" = forbidden ] || fail "not forbidden: ${cmd}"
    done
    for cmd in "git status" "cat .env.example" "rm -rf /tmp/x"; do
        read -ra words <<<"${cmd}"
        [ "$(check "${words[@]}" | jq -c .matchedRules)" = '[]' ] || fail "matched: ${cmd}"
    done
}

@test "codex: requirements.toml is valid TOML with the same rules as the .rules file" {
    python3 -c 'import tomllib' 2>/dev/null || skip "python3 with tomllib not installed"
    render codex-requirements > "${BATS_TEST_TMPDIR}/requirements.toml"
    run python3 -I -c '
import json, sys, tomllib
with open(sys.argv[1], "rb") as f:
    doc = tomllib.load(f)
for r in doc["rules"]["prefix_rules"]:
    words = [t["token"] for t in r["pattern"]]
    print(json.dumps([words, r["decision"], r["justification"]]))
' "${BATS_TEST_TMPDIR}/requirements.toml"
    [ "${status}" -eq 0 ] || fail "${output}"
    expected="$(jq -c '.rules[] | select(.scope | index("container")) | .why as $why | (.commands // [])[] | [., "forbidden", $why]' "${SOURCE}")"
    [ "$(jq -c . <<<"${output}")" = "${expected}" ] || fail "--- got:" "${output}" "--- expected:" "${expected}"
}

@test "codex: requirements.toml turns the background daemon off and says why" {
    run render codex-requirements
    [ "${status}" -eq 0 ]
    # The lines of the [features] table, up to the next table
    features="$(awk '/^\[/ { inside = ($0 == "[features]"); next } inside && NF && !/^#/' <<<"${output}")"
    [ "${features}" = $'daemon_auto_start = false\ndaemon_updates = false' ] || fail "[features] is:" "${features}"
    comment="$(grep '^#' <<<"${output}")"
    [[ "${comment}" == *"ADR-0010"* ]] || fail "the comment doesn't name ADR-0010:" "${comment}"
    [[ "${comment}" == *"guard, not a preference about updates"* ]] || fail "the comment doesn't give the reason:" "${comment}"
    # Only this file: a .rules file has no features.
    run render codex-rules
    assert_output_lacks "daemon"
}

# --- errors ----------------------------------------------------------------------

@test "an unknown or missing target fails with the list of targets" {
    for args in "" "copilot" "agy extra"; do
        read -ra words <<<"${args}"
        run render "${words[@]}"
        [ "${status}" -eq 1 ] || fail "'${args}': exit ${status}"
        for target in "${TARGETS[@]}" --write; do assert_output_contains "${target}"; done
    done
}

@test "a misspelled scope or CLI name in the source fails instead of dropping the rule" {
    use_fixture
    edit_source '.rules[0].scope = ["contaner"]'
    run fixture_render claude-managed
    [ "${status}" -eq 1 ]
    assert_output_contains "contaner"
    cp "${SOURCE}" "${FIX}/.agents/"
    edit_source '.rules[0].not_expressible = {"calude": "a long enough reason here"}'
    run fixture_render claude-managed
    [ "${status}" -eq 1 ]
    assert_output_contains "calude"
}

@test "a missing or invalid source fails without printing a rule file" {
    use_fixture
    printf '{' > "${FIX}/.agents/guards.json"
    run --separate-stderr fixture_render agy
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
    rm "${FIX}/.agents/guards.json"
    run --separate-stderr fixture_render agy
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}
