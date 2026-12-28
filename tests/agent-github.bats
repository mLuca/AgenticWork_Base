#!/usr/bin/env bats
# scripts/agent-github.sh: shared GitHub helpers of the agent recipes (spec 0001 §4.1, §4.2, §4.6).
# `gh` is always the stub from stub-gh.bash; pushes land in a local bare repository.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GIT_ASKPASS SSH_ASKPASS
    ORIGIN=https://github.com/acme/widgets.git
    R="${BATS_TEST_TMPDIR}/repo"
    git_init "${R}"
    cd "${R}" || return 1
    git remote add origin "${ORIGIN}"
    printf '.env\n' > .gitignore
    commit_all "init"
}

# Run a snippet the way a recipe does: strict mode, library sourced. Usage: run agh '<bash code>'
agh() {
    bash -c 'set -euo pipefail; . "${REPO_ROOT}/scripts/agent-github.sh"; '"$1"
}

# The token `gh` actually receives, reported by the stub's credential helper.
delivered_token() {
    agh 'agh_gh auth git-credential get < /dev/null' | sed -n 's/^password=//p'
}

# rules <type>... -> branch-rules JSON; `checks` stands for a required_status_checks rule that lists
# the approval check, `other-checks` for one that does not.
rules() {
    local t sep="" out="["
    for t in "$@"; do
        case "${t}" in
            checks) out+="${sep}"'{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Template checks"},{"context":"Completed tasks carry the approved tag"}]}}' ;;
            other-checks) out+="${sep}"'{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Template checks"}]}}' ;;
            *) out+="${sep}{\"type\":\"${t}\"}" ;;
        esac
        sep=,
    done
    printf '%s]\n' "${out}"
}

RULES_CALL='api *repos/acme/widgets/rules/branches/main*'

# A bare remote behind the https origin, a token, and a task branch with one commit.
push_setup() {
    BARE="${BATS_TEST_TMPDIR}/remote.git"
    git init -q --bare -b main "${BARE}"
    stub_git_push_setup "${BARE}"
    printf 'GH_TOKEN=tok-push\n' > .env
    git switch -q -c task/t-1-one
    git commit -q --allow-empty -m "work"
}

# An https origin that wants a credential: a fetch succeeds only when Git's credential helpers answer
# with tok-good, and then reads a local bare repository. Every fetch says <text> (default: nothing),
# and $FETCH_LOG gets one line per attempt. Usage: fetch_setup [<text>]
fetch_setup() {
    BARE="${BATS_TEST_TMPDIR}/remote.git"
    git init -q --bare -b main "${BARE}"
    git push -q "${BARE}" HEAD:refs/heads/main
    REAL_GIT="$(command -v git)"
    FETCH_LOG="${BATS_TEST_TMPDIR}/fetch.log"
    FETCH_SAYS="${1:-}"
    export BARE REAL_GIT FETCH_LOG FETCH_SAYS
    : > "${FETCH_LOG}"
    cat > "${STUB_GH_DIR}/bin/git" <<'STUB'
#!/usr/bin/env bash
n=1
while [[ "${!n:-}" == -* ]]; do
    case "${!n}" in -c | -C) n=$((n + 2)) ;; *) n=$((n + 1)) ;; esac
done
[ "${!n:-}" = fetch ] || exec "${REAL_GIT}" "$@"
printf 'token=%s prompt=%s askpass=%s %s\n' "$([ -n "${GH_TOKEN:-}" ] && echo set || echo unset)" \
    "${GIT_TERMINAL_PROMPT-unset}" "${GIT_ASKPASS-unset}" "$*" >> "${FETCH_LOG}"
[ -z "${FETCH_SAYS}" ] || printf '%s\n' "${FETCH_SAYS}" >&2
cred="$(printf 'protocol=https\nhost=github.com\n\n' | "${REAL_GIT}" "${@:1:n-1}" credential fill 2>/dev/null)"
case "${cred}" in
    *password=tok-good*) exec "${REAL_GIT}" -c "url.${BARE}.insteadOf=https://github.com/acme/widgets.git" "$@" ;;
    *password=*) echo "fatal: Authentication failed for 'https://github.com/acme/widgets.git/'" >&2 ;;
    *) echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" >&2 ;;
esac
exit 128
STUB
    chmod +x "${STUB_GH_DIR}/bin/git"
    hash -r
}

# --- sourcing and exit codes ----------------------------------------------------

@test "library: sources silently (also twice) in strict mode and names the exit codes" {
    run agh '. "${REPO_ROOT}/scripts/agent-github.sh"
        echo "${AGH_OK} ${AGH_ERROR} ${AGH_IDLE} ${AGH_NEEDS_HOST}"'
    [ "${status}" -eq 0 ]
    [ "${output}" = "0 1 2 3" ]
}

# --- main worktree root ---------------------------------------------------------

@test "main root: absolute from the main checkout, a subdirectory and a linked worktree" {
    git worktree add -q .worktrees/w -b task/w
    mkdir -p sub/dir .worktrees/w/deep
    for d in . sub/dir .worktrees/w .worktrees/w/deep; do
        run agh "cd '${d}'; agh_main_root"
        [ "${status}" -eq 0 ]
        [ "${output}" = "${R}" ] || fail "from ${d}: ${output}"
    done
}

@test "main root: CDPATH cannot redirect it" {
    mkdir -p "${BATS_TEST_TMPDIR}/elsewhere/.git"
    CDPATH="${BATS_TEST_TMPDIR}/elsewhere" run agh 'agh_main_root'
    [ "${output}" = "${R}" ]
}

@test "main root: an error outside a git checkout" {
    run agh 'cd /; agh_main_root'
    [ "${status}" -eq 1 ]
    assert_output_contains "not inside a git checkout"
}

# --- token loading --------------------------------------------------------------

@test "token: plain value" {
    printf 'OTHER=x\nGH_TOKEN=tok-plain\nMY_GH_TOKEN=no\n' > .env
    [ "$(delivered_token)" = "tok-plain" ]
}

@test "token: CRLF line endings, with and without quotes" {
    printf 'GH_TOKEN=tok-crlf\r\nOTHER=x\r\n' > .env
    [ "$(delivered_token)" = "tok-crlf" ]
    printf 'GH_TOKEN="tok-crlf-q"\r\n' > .env
    [ "$(delivered_token)" = "tok-crlf-q" ]
}

@test "token: surrounding single or double quotes are stripped, unbalanced ones are kept" {
    printf 'GH_TOKEN="tok-dq"\n' > .env
    [ "$(delivered_token)" = "tok-dq" ]
    printf "GH_TOKEN='tok-sq'\n" > .env
    [ "$(delivered_token)" = "tok-sq" ]
    printf 'GH_TOKEN="tok-open\n' > .env
    [ "$(delivered_token)" = '"tok-open' ]
}

@test "token: '=' inside the value is kept" {
    printf 'GH_TOKEN=tok=a=b==\n' > .env
    [ "$(delivered_token)" = "tok=a=b==" ]
}

@test "token: the last uncommented line wins" {
    printf 'GH_TOKEN=tok-old\nGH_TOKEN=tok-new\n# GH_TOKEN=tok-comment\n#GH_TOKEN=tok-comment2\n' > .env
    [ "$(delivered_token)" = "tok-new" ]
}

@test "token: .env is never executed" {
    printf 'touch pwned-line\nGH_TOKEN=$(touch pwned-sub)`touch pwned-tick`\n' > .env
    [ "$(delivered_token)" = '$(touch pwned-sub)`touch pwned-tick`' ]
    run ls
    assert_output_lacks "pwned"
}

@test "token: read from the main checkout's .env when called in a linked worktree" {
    printf 'GH_TOKEN=tok-main\n' > .env
    git worktree add -q .worktrees/w -b task/w
    printf 'GH_TOKEN=tok-worktree\n' > .worktrees/w/.env
    cd .worktrees/w
    [ "$(delivered_token)" = "tok-main" ]
}

@test "token: .env wins over the environment, which is the fallback" {
    export GH_TOKEN=tok-env
    [ "$(delivered_token)" = "tok-env" ]
    printf '# GH_TOKEN=tok-comment\nGH_TOKEN=\n' > .env
    [ "$(delivered_token)" = "tok-env" ]
    printf 'GH_TOKEN=tok-file\n' > .env
    [ "$(delivered_token)" = "tok-file" ]
}

@test "token: agh_load_token reports a missing token with exit 3 and no output" {
    run agh 'agh_load_token'
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
}

@test "token: reaches gh but not the caller's environment, even with allexport" {
    printf 'GH_TOKEN=tok-secret\n' > .env
    stub_gh_respond 'api user' '{}'
    run agh 'set -a; agh_load_token; agh_gh api user; env'
    [ "${status}" -eq 0 ]
    assert_output_contains "PATH="
    assert_output_lacks "tok-secret"
    [ "$(cat "${STUB_GH_LOG}")" = "token=set api user" ]
}

@test "token: never printed under xtrace, and the caller's xtrace stays on" {
    push_setup
    printf 'GH_TOKEN=tok-secret\n' > .env
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request non_fast_forward deletion checks)"
    run agh 'set -x; agh_load_token; agh_verify_main_rules; agh_push -u origin task/t-1-one; echo done'
    [ "${status}" -eq 0 ]
    assert_output_contains "+ echo done"
    assert_output_lacks "tok-secret"
}

# --- gh wrapper -----------------------------------------------------------------

@test "gh wrapper: stdout and stderr stay separate, arguments are passed through" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --stderr "a notice" 'pr view *' '{"n":1}'
    run --separate-stderr agh 'agh_gh pr view "a b" --json n'
    [ "${status}" -eq 0 ]
    [ "${output}" = '{"n":1}' ]
    [ "${stderr}" = "a notice" ]
    [ "$(cat "${STUB_GH_LOG}")" = "token=set pr view a b --json n" ]
}

@test "gh wrapper: a failure keeps gh's message and becomes exit 1, never idle or needs-host" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --rc 2 --stderr "gh: Not Found (HTTP 404)" 'api *'
    run agh 'agh_gh api repos/x/y'
    [ "${status}" -eq 1 ]
    assert_output_contains "HTTP 404"
    assert_output_lacks "token invalid"
}

@test "gh wrapper: the token is masked if gh echoes it in an error" {
    printf 'GH_TOKEN=tok-secret\n' > .env
    stub_gh_respond --rc 1 --stderr "bad header: tok-secret" 'api *'
    run agh 'agh_gh api user'
    [ "${status}" -eq 1 ]
    assert_output_contains "bad header: ***"
    assert_output_lacks "tok-secret"
}

@test "gh wrapper: a 401 names the token problem, prints the host commands and exits 3" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --rc 1 --stderr "gh: Bad credentials (HTTP 401)" 'api *'
    run --separate-stderr agh 'agh_set_host_fallback publish "git push -u origin task/x" "gh pr create --draft"
        out="$(agh_gh api user)"; echo not-reached'
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
    output="${stderr}"
    assert_output_contains "token invalid or expired, see .env.example"
    assert_output_contains "git push -u origin task/x"
    assert_output_contains "gh pr create --draft"
}

@test "gh wrapper: without a token gh is not called, host commands and exit 3" {
    run agh 'agh_set_host_fallback pr-status "gh pr checks 7"; agh_gh pr view 7'
    [ "${status}" -eq 3 ]
    assert_output_contains "no GH_TOKEN"
    assert_output_contains "gh pr checks 7"
    [ ! -s "${STUB_GH_LOG}" ]
}

# --- Tier 0 printer -------------------------------------------------------------

@test "tier 0: prints action, reason and exact commands to stderr and exits 3" {
    run --separate-stderr agh 'agh_tier0 publish "no token" "git push -u origin task/x" "gh pr create --title \"A b\""; echo not-reached'
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
    output="${stderr}"
    assert_output_contains "publish"
    assert_output_contains "no token"
    assert_output_contains "    git push -u origin task/x"$'\n'"    gh pr create --title \"A b\""
}

# --- origin check ---------------------------------------------------------------

@test "origin: https GitHub URLs with and without .git give owner/repo" {
    for url in https://github.com/acme/widgets.git https://github.com/acme/widgets; do
        git remote set-url origin "${url}"
        run agh 'agh_origin_repo'
        [ "${status}" -eq 0 ]
        [ "${output}" = "acme/widgets" ]
    done
    git remote set-url origin https://github.com/acme/my.dotted_repo.git
    [ "$(agh 'agh_origin_repo')" = "acme/my.dotted_repo" ]
}

@test "origin: SSH URLs fail with the exact switch command" {
    for url in git@github.com:acme/widgets.git ssh://git@github.com/acme/widgets.git ssh://git@github.com:22/acme/widgets; do
        git remote set-url origin "${url}"
        run agh 'agh_origin_repo'
        [ "${status}" -eq 1 ] || fail "accepted ${url}"
        assert_output_contains "git remote set-url origin https://github.com/acme/widgets.git"
    done
}

@test "origin: other hosts, look-alikes, extra path parts and a missing origin fail" {
    for url in https://gitlab.com/acme/widgets.git https://github.com.evil.test/acme/widgets \
        http://github.com/acme/widgets https://github.com/acme https://github.com/acme/widgets/extra \
        https://github.com/acme/.git /srv/git/widgets.git; do
        git remote set-url origin "${url}"
        run agh 'agh_origin_repo'
        [ "${status}" -eq 1 ] || fail "accepted ${url}"
        assert_output_contains "https://github.com/<owner>/<repo>"
    done
    git remote remove origin
    run agh 'agh_origin_repo'
    [ "${status}" -eq 1 ]
    assert_output_contains "no 'origin' remote"
}

@test "origin: credentials embedded in the URL are refused and not echoed" {
    git remote set-url origin https://user:hunter2@github.com/acme/widgets.git
    run agh 'agh_origin_repo'
    [ "${status}" -eq 1 ]
    assert_output_contains "https://github.com/<owner>/<repo>"
    assert_output_lacks "hunter2"
}

@test "origin: a push URL that differs from the checked URL is refused" {
    git remote set-url --push origin https://github.com/other/repo.git
    run agh 'agh_origin_repo'
    [ "${status}" -eq 1 ]
    assert_output_contains "push URL"
    git config --unset-all remote.origin.pushurl
    git config url.git@github.com:.pushInsteadOf https://github.com/
    run agh 'agh_origin_repo'
    [ "${status}" -eq 1 ]
    assert_output_contains "push URL"
}

# --- rule verification ----------------------------------------------------------

@test "rules: all required rules and the approval check verify silently" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request non_fast_forward deletion checks)"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "rules: each missing rule fails closed and is named" {
    printf 'GH_TOKEN=tok\n' > .env
    all=(pull_request non_fast_forward deletion checks)
    for missing in "${all[@]}"; do
        keep=()
        for t in "${all[@]}"; do [ "${t}" = "${missing}" ] || keep+=("${t}"); done
        stub_gh_reset
        stub_gh_respond "${RULES_CALL}" "$(rules "${keep[@]}")"
        run agh 'agh_set_host_fallback publish "git push -u origin task/x"; agh_verify_main_rules'
        [ "${status}" -eq 3 ] || fail "verified without ${missing}"
        [ "${missing}" != checks ] || missing="Completed tasks carry the approved tag"
        assert_output_contains "${missing}"
        assert_output_contains "git push -u origin task/x"
    done
}

@test "rules: required checks without the approval check fail closed" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request non_fast_forward deletion other-checks)"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 3 ]
    assert_output_contains "Completed tasks carry the approved tag"
    assert_output_lacks "rule pull_request"
}

@test "rules: API errors and unusable answers fail closed" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --rc 1 --stderr "gh: Server Error (HTTP 502)" "${RULES_CALL}" "$(rules pull_request non_fast_forward deletion checks)"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 3 ]
    assert_output_contains "not verified"
    for answer in '' '[]' 'not json' '{"message":"Not Found"}' '["pull_request"]'; do
        stub_gh_reset
        stub_gh_respond "${RULES_CALL}" "${answer}"
        run agh 'agh_verify_main_rules'
        [ "${status}" -eq 3 ] || fail "verified on answer: ${answer}"
        assert_output_contains "not verified"
    done
}

@test "rules: a failed check inside a condition still reports failure" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond "${RULES_CALL}" '[]'
    run agh 'if agh_verify_main_rules; then echo VERIFIED; else echo "rc=$?"; fi'
    assert_output_contains "rc=3"
    assert_output_lacks "VERIFIED"
}

@test "rules: no token and a 401 print the host commands once" {
    run agh 'agh_set_host_fallback publish "git push -u origin task/x"; agh_verify_main_rules'
    [ "${status}" -eq 3 ]
    [ "$(grep -c 'git push -u origin task/x' <<<"${output}")" -eq 1 ]
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --rc 1 --stderr "gh: Bad credentials (HTTP 401)" "${RULES_CALL}"
    run agh 'agh_set_host_fallback publish "git push -u origin task/x"; agh_verify_main_rules'
    [ "${status}" -eq 3 ]
    assert_output_contains "token invalid or expired"
    [ "$(grep -c 'git push -u origin task/x' <<<"${output}")" -eq 1 ]
}

@test "rules: rules spread over several pages are combined" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request non_fast_forward)$(rules deletion checks)"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 0 ]
    grep -q -- '--paginate' "${STUB_GH_LOG}"
}

@test "rules: the approval check is a real CI job name" {
    name="$(agh 'echo "${AGH_APPROVAL_CHECK}"')"
    [ -n "${name}" ]
    grep -rqF "name: ${name}" "${REPO_ROOT}/.github/workflows/"
}

@test "required checks: one name per line, without duplicates" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request checks other-checks)"
    run agh 'agh_required_checks'
    [ "${status}" -eq 0 ]
    [ "${output}" = "Completed tasks carry the approved tag"$'\n'"Template checks" ]
}

@test "required checks: an answer that is not a rule list is an error with a message" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond "${RULES_CALL}" '{"message":"Not Found"}'
    run --separate-stderr agh 'agh_required_checks'
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"unexpected answer"* ]]
}

@test "required checks: none, or an API error, is a failure and never an empty success" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --once "${RULES_CALL}" "$(rules pull_request)"
    stub_gh_respond --rc 1 --stderr "gh: Server Error (HTTP 502)" "${RULES_CALL}"
    run --separate-stderr agh 'agh_required_checks'
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"no required checks"* ]]
    run --separate-stderr agh 'agh_required_checks'
    [ "${status}" -eq 1 ]
    [ -z "${output}" ]
}

# --- git stub -------------------------------------------------------------------

@test "git stub: only the push subcommand is intercepted" {
    push_setup
    git -C "${R}" -c user.name=x commit -q --allow-empty -m push
    [ ! -s "${STUB_GIT_LOG}" ]
    [ "$(git log -1 --format=%s)" = push ]
    git -C "${R}" -c user.name=x push -q origin task/t-1-one
    [ "$(wc -l < "${STUB_GIT_LOG}")" -eq 1 ]
}

@test "git stub: git cannot reach the network, even when the push wrapper is bypassed" {
    push_setup
    run "${STUB_GIT_REAL}" -c protocol.https.allow=always push origin task/t-1-one
    [ "${status}" -ne 0 ]
    assert_output_contains "transport 'https' not allowed"
}

# --- push helper ----------------------------------------------------------------

@test "push: updates the branch on origin, sets upstream, keeps stdout empty" {
    push_setup
    run --separate-stderr agh 'agh_push -u origin task/t-1-one'
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ -z "${output}" ]
    [ "$(git -C "${BARE}" rev-parse refs/heads/task/t-1-one)" = "$(git rev-parse HEAD)" ]
    [ "$(git rev-parse --abbrev-ref '@{upstream}')" = "origin/task/t-1-one" ]
    run cat "${STUB_GIT_LOG}"
    assert_output_lacks "force"
}

@test "push: only the per-command credential helper is asked, and it gets the token" {
    push_setup
    git config credential.helper '!echo password=from-other-helper; echo username=other; :'
    GIT_ASKPASS=/bin/false run agh 'agh_push origin task/t-1-one; env'
    [ "${status}" -eq 0 ]
    assert_output_lacks "tok-push"
    grep -qx 'password=tok-push' "${STUB_GIT_CREDENTIAL}"
    run cat "${STUB_GIT_LOG}"
    assert_output_contains "token=set prompt=0 askpass= "
    [ -z "$(git config --get-regexp '^credential\..*gh' || true)" ]
}

@test "push: force options and any other option are refused before git runs" {
    push_setup
    for opt in --force -f -uf --force-with-lease --force-if-includes --mirror --all --tags --no-verify --forc; do
        run agh "agh_push ${opt} origin task/t-1-one"
        [ "${status}" -eq 1 ] || fail "accepted ${opt}"
        assert_output_contains "refusing"
        run agh "agh_push origin task/t-1-one ${opt}"
        [ "${status}" -eq 1 ] || fail "accepted trailing ${opt}"
    done
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "push: main, master and every spelling of them are refused, also for --delete" {
    push_setup
    for ref in main master refs/heads/main refs/heads/master HEAD:main task/t-1-one:main \
        task/t-1-one:refs/heads/main :main +main; do
        run agh "agh_push origin '${ref}'"
        [ "${status}" -eq 1 ] || fail "accepted ${ref}"
        assert_output_contains "refusing"
        run agh "agh_push --delete origin '${ref}'"
        [ "${status}" -eq 1 ] || fail "accepted --delete ${ref}"
    done
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "push: only task/, plan/ and fix/ branches of origin, one at a time" {
    push_setup
    for args in 'origin' '' 'origin HEAD' 'origin +task/t-1-one' 'origin feature/x' 'origin task/' \
        'origin refs/tags/base-image/v9.9.9' 'origin "task/*"' 'upstream task/t-1-one' \
        'origin task/t-1-one main'; do
        run agh "agh_push ${args}"
        [ "${status}" -eq 1 ] || fail "accepted: ${args}"
    done
    [ ! -s "${STUB_GIT_LOG}" ]
    for b in plan/p fix/f; do
        git branch "${b}"
        run agh "agh_push origin ${b}"
        [ "${status}" -eq 0 ] || fail "${b}: ${output}"
    done
}

@test "push: push refspecs in the git config cannot redirect the branch to main" {
    push_setup
    git config --add remote.origin.push '+refs/heads/task/*:refs/heads/main'
    git config --replace-all remote.origin.push '+refs/heads/task/t-1-one:refs/heads/main'
    run agh 'agh_push origin task/t-1-one'
    [ "${status}" -eq 0 ]
    git -C "${BARE}" rev-parse --verify --quiet refs/heads/task/t-1-one
    run git -C "${BARE}" rev-parse --verify --quiet refs/heads/main
    [ "${status}" -ne 0 ]
}

@test "push: a rewritten branch is rejected and the remote keeps its commits" {
    push_setup
    agh 'agh_push origin task/t-1-one' 2>/dev/null
    before="$(git -C "${BARE}" rev-parse refs/heads/task/t-1-one)"
    git commit -q --amend --allow-empty -m "rewritten"
    run agh 'agh_push origin task/t-1-one'
    [ "${status}" -eq 1 ]
    assert_output_contains "non-fast-forward"
    [ "$(git -C "${BARE}" rev-parse refs/heads/task/t-1-one)" = "${before}" ]
}

@test "push: --delete removes the remote branch" {
    push_setup
    agh 'agh_push origin task/t-1-one' 2>/dev/null
    run agh 'agh_push --delete origin task/t-1-one'
    [ "${status}" -eq 0 ] || fail "${output}"
    run git -C "${BARE}" rev-parse --verify --quiet refs/heads/task/t-1-one
    [ "${status}" -ne 0 ]
}

@test "push: GitHub's workflow-file rejection is reported as a host push with exit 3" {
    push_setup
    stub_git_push_reject ' ! [remote rejected] task/t-1-one -> task/t-1-one (refusing to allow a Personal Access Token to create or update workflow `.github/workflows/ci.yml` without `workflow` scope)
error: failed to push some refs'
    run agh 'agh_set_host_fallback publish "git push -u origin task/t-1-one"; agh_push -u origin task/t-1-one'
    [ "${status}" -eq 3 ]
    assert_output_contains "needs host push (workflow files changed)"
    assert_output_contains "    git push -u origin task/t-1-one"
}

@test "push: an authentication failure names the token problem and exits 3" {
    push_setup
    stub_git_push_reject "remote: Invalid username or token. Password authentication is not supported for Git operations.
fatal: Authentication failed for 'https://github.com/acme/widgets.git/'"
    run agh 'agh_push origin task/t-1-one'
    [ "${status}" -eq 3 ]
    assert_output_contains "token invalid or expired, see .env.example"
    assert_output_lacks "workflow files changed"
}

@test "push: any other failure is an error, not a host push" {
    push_setup
    stub_git_push_reject "remote: Internal Server Error"
    run agh 'agh_push origin task/t-1-one'
    [ "${status}" -eq 1 ]
    assert_output_contains "Internal Server Error"
}

@test "push: without a token, or with an SSH origin, nothing is pushed" {
    push_setup
    rm .env
    run agh 'agh_set_host_fallback publish "git push -u origin task/t-1-one"; agh_push -u origin task/t-1-one'
    [ "${status}" -eq 3 ]
    assert_output_contains "    git push -u origin task/t-1-one"
    printf 'GH_TOKEN=tok\n' > .env
    git remote set-url origin git@github.com:acme/widgets.git
    run agh 'agh_push -u origin task/t-1-one'
    [ "${status}" -eq 1 ]
    assert_output_contains "git remote set-url origin https://github.com/acme/widgets.git"
    [ ! -s "${STUB_GIT_LOG}" ]
}

# --- fetch helper ---------------------------------------------------------------

@test "fetch: an origin that asks for nothing is fetched without a token, gh or the https check" {
    fetch_setup
    rm "${STUB_GH_DIR}/bin/git"
    git remote set-url origin "${BARE}"
    printf 'GH_TOKEN=tok-good\n' > .env
    run --separate-stderr agh 'agh_fetch --prune origin; echo "token=${_AGH_TOKEN:-none}"'
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [ "${output}" = "token=none" ]
    [[ "${stderr}" == *"origin/main"* ]] || fail "${stderr}"
    [ "$(git rev-parse refs/remotes/origin/main)" = "$(git rev-parse HEAD)" ]
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "fetch: configured credential helpers are never asked, with or without a token" {
    fetch_setup
    # Either helper would let the tokenless attempt through.
    helper="!touch '${BATS_TEST_TMPDIR}/helper-called'; echo username=other; echo password=tok-good; :"
    git config credential.helper "${helper}"
    git config credential.https://github.com.helper "${helper}"
    GIT_ASKPASS=/bin/false run agh 'agh_fetch origin'
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    run cat "${FETCH_LOG}"
    [ "${#lines[@]}" -eq 1 ]
    assert_output_contains "token=unset prompt=0 askpass= "
    printf 'GH_TOKEN=tok-good\n' > .env
    run agh 'agh_fetch origin'
    [ "${status}" -eq 0 ] || fail "${output}"
    [ ! -e "${BATS_TEST_TMPDIR}/helper-called" ]
}

@test "fetch: a private origin is retried once with the token, which is masked and never traced" {
    fetch_setup "remote: hello tok-good"
    printf 'GH_TOKEN=tok-good\n' > .env
    run --separate-stderr agh 'set -x; agh_fetch --prune origin; unset FETCH_SAYS; env'
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [[ "${output}" != *tok-good* ]] || fail "${output}"
    output="${stderr}"
    assert_output_contains "remote: hello ***"
    assert_output_lacks "tok-good"
    assert_output_lacks "could not read Username"
    [ "$(git rev-parse refs/remotes/origin/main)" = "$(git rev-parse HEAD)" ]
    run cat "${FETCH_LOG}"
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == "token=unset "* ]]
    [[ "${lines[1]}" == "token=set prompt=0 askpass= "*"fetch --prune origin" ]]
    assert_output_lacks "tok-good"
}

@test "fetch: without a token a private origin prints the host commands once and exits 3" {
    fetch_setup
    run --separate-stderr agh 'agh_set_host_fallback "sync main" "git pull --ff-only"; agh_fetch origin; echo not-reached'
    [ "${status}" -eq 3 ]
    [ -z "${output}" ]
    output="${stderr}"
    assert_output_contains "no GH_TOKEN"
    [ "$(grep -c '^    git pull --ff-only' <<<"${output}")" -eq 1 ]
}

@test "fetch: a rejected token names the token problem, masks it and exits 3" {
    fetch_setup "remote: bad tok-bad"
    printf 'GH_TOKEN=tok-bad\n' > .env
    run agh 'agh_set_host_fallback "sync main" "git pull --ff-only"; agh_fetch origin'
    [ "${status}" -eq 3 ]
    assert_output_contains "token invalid or expired, see .env.example"
    assert_output_contains "    git pull --ff-only"
    assert_output_contains "remote: bad ***"
    assert_output_lacks "tok-bad"
}

@test "fetch: the token goes only to an https GitHub origin" {
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    git remote set-url origin https://gitlab.com/acme/widgets.git
    run agh 'agh_fetch origin'
    [ "${status}" -eq 1 ]
    assert_output_contains "https://github.com/<owner>/<repo>"
    run cat "${FETCH_LOG}"
    [ "${#lines[@]}" -eq 1 ]
    assert_output_lacks "token=set"
}

@test "fetch: any other failure keeps git's message intact and is an error, without a retry" {
    fetch_setup
    rm "${STUB_GH_DIR}/bin/git"
    git remote set-url origin "${BATS_TEST_TMPDIR}/nowhere.git"
    printf 'GH_TOKEN=tok-good\n' > .env
    run agh 'agh_fetch origin'
    [ "${status}" -eq 1 ]
    assert_output_contains "'${BATS_TEST_TMPDIR}/nowhere.git' does not appear to be a git repository"
    assert_output_contains "could not fetch from origin"
    assert_output_lacks "***"
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "masking: output is unchanged while no token is loaded" {
    run agh '_agh_show_masked "a *b* c"; _AGH_TOKEN="b"; _agh_show_masked "a *b* c"'
    [ "${output}" = "a *b* c"$'\n'"a ***** c" ]
}

# --- Tier 0 before the origin check ----------------------------------------------

@test "tier 0: without a token an SSH origin still gives the host commands and exit 3" {
    push_setup
    rm .env
    git remote set-url origin git@github.com:acme/widgets.git
    for call in agh_verify_main_rules agh_required_checks 'agh_push -u origin task/t-1-one'; do
        run agh "agh_set_host_fallback publish 'git push -u origin task/t-1-one'; ${call}"
        [ "${status}" -eq 3 ] || fail "${call}: exit ${status}" "${output}"
        assert_output_contains "no GH_TOKEN"
        assert_output_lacks "origin uses SSH"
        [ "$(grep -c '^    git push -u origin task/t-1-one' <<<"${output}")" -eq 1 ]
    done
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "push: forbidden pushes stay an error without a token" {
    push_setup
    rm .env
    for args in '--force origin task/t-1-one' 'origin main'; do
        run agh "agh_push ${args}"
        [ "${status}" -eq 1 ] || fail "${args}: exit ${status}"
        assert_output_contains "refusing"
    done
}

# --- helpers for PR recipes -------------------------------------------------------

@test "sh_quote: a quoted value survives a shell unchanged, with quotes, spaces, newlines or empty" {
    local value
    for value in "it's" "'" "''a'" 'two  words' '' '$HOME `id` "x" \n *' $'line 1\nline 2'; do
        export value
        run agh 'eval "printf %s $(agh_sh_quote "${value}")"; printf .'
        [ "${status}" -eq 0 ] || fail "${value}: exit ${status}" "${output}"
        [ "${output}" = "${value}." ] || fail "expected <${value}.>, got <${output}>"
    done
    # Readable for the human who pastes it, and an empty value stays one argument.
    [ "$(agh "agh_sh_quote \"it's ok\"")" = "'it'\\''s ok'" ]
    [ "$(agh 'agh_sh_quote ""')" = "''" ]
}

# pr <number> <isDraft> <isCrossRepository> -> one entry of `gh pr list`
pr() { printf '{"url":"https://github.com/acme/widgets/pull/%s","isDraft":%s,"isCrossRepository":%s}' "$@"; }

@test "open_pr: prints the draft state and URL of the branch's open PR into main" {
    printf 'GH_TOKEN=tok-1\n' > .env
    for draft in true false; do
        stub_gh_reset
        stub_gh_respond 'pr list *' "[$(pr 7 "${draft}" false)]"
        run --separate-stderr agh 'agh_open_pr acme/widgets task/t-1-one'
        [ "${status}" -eq 0 ]
        [ "${output}" = "${draft} https://github.com/acme/widgets/pull/7" ] || fail "${output}"
    done
    grep -q '^token=set pr list -R acme/widgets --head task/t-1-one --base main --state open ' "${STUB_GH_LOG}"
}

@test "open_pr: leaves out a fork's PR from a branch with the same name" {
    printf 'GH_TOKEN=tok-1\n' > .env
    stub_gh_respond --once 'pr list *' "[$(pr 99 false true),$(pr 7 true false)]"
    stub_gh_respond 'pr list *' "[$(pr 99 false true)]"
    [ "$(agh 'agh_open_pr acme/widgets task/t-1-one')" = "true https://github.com/acme/widgets/pull/7" ]
    run agh 'agh_open_pr acme/widgets task/t-1-one'
    [ "${status}" -eq 0 ]
    [ -z "${output}" ] || fail "${output}"
}

@test "open_pr: no open PR gives empty output and success" {
    printf 'GH_TOKEN=tok-1\n' > .env
    stub_gh_respond 'pr list *' '[]'
    run agh 'agh_open_pr acme/widgets task/t-1-one'
    [ "${status}" -eq 0 ]
    [ -z "${output}" ] || fail "${output}"
}

@test "open_pr: a failed call, a rejected token and an odd answer never read as 'no PR'" {
    printf 'GH_TOKEN=tok-1\n' > .env
    stub_gh_respond --once --rc 1 --stderr "HTTP 502" 'pr list *'
    stub_gh_respond --once --rc 1 --stderr "HTTP 401: Bad credentials" 'pr list *'
    stub_gh_respond 'pr list *' '{"message":"odd"}'
    run agh 'agh_open_pr acme/widgets task/t-1-one'
    [ "${status}" -eq 1 ] || fail "502: exit ${status}"
    run agh 'agh_open_pr acme/widgets task/t-1-one'
    [ "${status}" -eq 3 ] || fail "401: exit ${status}"
    run agh 'agh_open_pr acme/widgets task/t-1-one'
    [ "${status}" -eq 1 ] || fail "odd: exit ${status}"
    assert_output_contains "unexpected answer from gh pr list"
}

# --- agent CLI settings (soft guard) --------------------------------------------

@test "settings: .env files are denied to Claude Code, .env.example stays readable" {
    run jq -r '.permissions.deny[]' "${REPO_ROOT}/.claude/settings.json"
    [ "${status}" -eq 0 ]
    # `//` anchors the pattern at the filesystem root, so it also covers the main checkout's .env from a
    # worktree. An exception can't reach such a pattern, so no rule may name or match .env.example.
    grep -Fxq -- 'Read(//**/.env)' <<<"${output}" || fail "missing deny rule: Read(//**/.env)"
    for rule in 'Read(//**/.env*)' 'Read(//**/.env.*)' 'Bash(cat .env*)'; do
        ! grep -Fxq -- "${rule}" <<<"${output}" || fail "also denies .env.example: ${rule}"
    done
}
