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

# pull_request <approvals> <dismiss stale> <last push>: a pull_request rule with these settings.
pull_request() {
    printf '{"type":"pull_request","parameters":{"required_approving_review_count":%s,"dismiss_stale_reviews_on_push":%s,"require_last_push_approval":%s}}\n' "$@"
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

# --- declared tier (spec 0003 §4.3) ------------------------------------------------

# main_config <json>: commit it as .agenticwork.json. Call it on main, before push_setup.
main_config() {
    printf '%s\n' "$1" > .agenticwork.json
    commit_all "config"
}

# From here on every git process logs whether a token is in its environment, then runs as before.
watch_git() {
    GIT_ENV_LOG="${BATS_TEST_TMPDIR}/git-env.log"
    GIT_WATCHED="$(command -v git)"
    export GIT_ENV_LOG GIT_WATCHED
    mkdir -p "${BATS_TEST_TMPDIR}/watch"
    cat > "${BATS_TEST_TMPDIR}/watch/git" <<'STUB'
#!/usr/bin/env bash
printf 'token=%s %s\n' "$([ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ] && echo set || echo unset)" "$*" >> "${GIT_ENV_LOG}"
exec "${GIT_WATCHED}" "$@"
STUB
    chmod +x "${BATS_TEST_TMPDIR}/watch/git"
    PATH="${BATS_TEST_TMPDIR}/watch:${PATH}"
    hash -r
}

@test "tier 0: a token in .env and in the environment is never loaded nor passed on" {
    main_config '{"github": {"tier": 0}}'
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    watch_git
    export GH_TOKEN=tok-good GITHUB_TOKEN=tok-good
    run agh 'agh_load_token || echo "rc=$? token=${_AGH_TOKEN:-none}"'
    [ "${output}" = "rc=3 token=none" ] || fail "${output}"
    for call in 'agh_fetch origin' 'agh_gh pr list' 'agh_gh pr create' agh_verify_main_rules agh_required_checks \
        'agh_push -u origin task/t-1-one'; do
        run --separate-stderr agh "agh_set_host_fallback x 'host command'; ${call}"
        [ "${status}" -eq 3 ] || fail "${call}: exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [[ "${stderr}" == *"declares tier 0"* && "${stderr}" != *"no GH_TOKEN"* ]] || fail "${call}: ${stderr}"
        [ "$(grep -c '^    host command$' <<<"${stderr}")" -eq 1 ] || fail "${call}: ${stderr}"
    done
    [ ! -s "${STUB_GH_LOG}" ]
    grep -q ' fetch ' "${GIT_ENV_LOG}"
    ! grep '^token=set' "${GIT_ENV_LOG}" || fail "git got the token"
}

@test "tier 0: a token loaded before main changed is dropped" {
    printf 'GH_TOKEN=tok\n' > .env
    run agh 'agh_load_token
        printf "%s" "{\"github\": {\"tier\": 0}}" > .agenticwork.json; git add -A; git commit -qm tier
        agh_gh pr create 2>/dev/null || echo "write=$?"
        agh_load_token || echo "rc=$? token=${_AGH_TOKEN:-none}"'
    [ "${output}" = "write=3"$'\n'"rc=3 token=none" ] || fail "${output}"
    [ ! -s "${STUB_GH_LOG}" ]
}

@test "tier 1: the listed reads get the token" {
    main_config '{"github": {"tier": 1}}'
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond '*' '[]'
    for call in 'pr list -R a/b --state open' 'pr view 7 --json url' 'run view 5 -R a/b --log-failed' \
        'api repos/a/b' 'api --paginate repos/a/b/rules/branches/main' 'api repos/a/b --jq .private'; do
        run agh "agh_gh ${call}"
        [ "${status}" -eq 0 ] || fail "${call}: exit ${status}" "${output}"
    done
    [ "$(grep -c '^token=set' "${STUB_GH_LOG}")" -eq 6 ]
}

@test "tier 1: every other gh call counts as a write, prints the host commands and exits 3" {
    main_config '{"github": {"tier": 1}}'
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond '*' '[]'
    for call in 'pr create' 'pr edit 7' 'pr ready 7' 'pr ready 7 --undo' 'pr close 7' 'pr comment 7 --body x' 'pr merge 7' \
        'pr review 7 --approve' 'run rerun 5' 'run' 'pr' 'repo view' 'auth git-credential get' '-R a/b pr list' \
        'api -X PATCH repos/a/b/pulls/7 --silent -f body=x' \
        'api repos/a/b -XPOST' 'api -X POST repos/a/b' 'api -XPOST repos/a/b' 'api --method=POST repos/a/b' \
        'api --method POST repos/a/b' 'api repos/a/b -fa=b' 'api repos/a/b -f a=b' 'api repos/a/b -Fa=b' \
        'api repos/a/b --field a=b' 'api repos/a/b --raw-field=a=b' 'api repos/a/b --input body.json' \
        'api repos/a/b --input=-' 'api graphql' 'api graphql -f query=x' 'api --paginate graphql' 'api user' 'api' \
        'api --paginate' 'api repos/a/b --jq' 'api --jq repos/a/b' 'api repos/a/b graphql' 'api -- repos/a/b'; do
        run agh "agh_set_host_fallback x 'host command'; agh_gh ${call}"
        [ "${status}" -eq 3 ] || fail "${call}: exit ${status}" "${output}"
        assert_output_contains "declares tier 1"
        [ "$(grep -c '^    host command$' <<<"${output}")" -eq 1 ] || fail "${call}: ${output}"
    done
    [ ! -s "${STUB_GH_LOG}" ] || fail "called gh:" "$(cat "${STUB_GH_LOG}")"
}

@test "tier 1: pushes and the check before them stop at the tier, before origin, rules or token matter" {
    main_config '{"github": {"tier": 1}}'
    push_setup
    git push -q origin task/t-1-one
    : > "${STUB_GIT_LOG}"
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request non_fast_forward deletion checks)"
    for case in https ssh no-token; do
        [ "${case}" != ssh ] || git remote set-url origin git@github.com:acme/widgets.git
        [ "${case}" != no-token ] || rm .env
        for call in agh_verify_main_rules 'agh_push -u origin task/t-1-one' 'agh_push --delete origin task/t-1-one'; do
            run agh "agh_set_host_fallback x 'host command'; ${call}"
            [ "${status}" -eq 3 ] || fail "${case}, ${call}: exit ${status}" "${output}"
            assert_output_contains "declares tier 1"
            assert_output_lacks "not verified"
            [ "$(grep -c '^    host command$' <<<"${output}")" -eq 1 ] || fail "${call}: ${output}"
        done
    done
    [ ! -s "${STUB_GIT_LOG}" ]
    [ ! -s "${STUB_GH_LOG}" ]
    # What is never allowed stays an error.
    run agh 'agh_push --force origin task/t-1-one'
    [ "${status}" -eq 1 ]
}

@test "tier 1: a private origin is fetched with the token, and the required checks are read" {
    main_config '{"github": {"tier": 1}}'
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    run agh 'agh_fetch origin'
    [ "${status}" -eq 0 ] || fail "${output}"
    stub_gh_respond "${RULES_CALL}" "$(rules checks)"
    run agh 'agh_required_checks'
    [ "${status}" -eq 0 ] || fail "${output}"
}

PLAN_403="gh: Upgrade to GitHub Pro or make this repository public to enable this feature. (HTTP 403)"

@test "tier 1: required checks are unknown on a plan without rulesets, any other failure is an error" {
    main_config '{"github": {"tier": 1}}'
    printf 'GH_TOKEN=tok\n' > .env
    while IFS='|' read -r want private message; do
        stub_gh_reset
        stub_gh_respond --rc 1 --stderr "${message}" "${RULES_CALL}"
        stub_gh_respond 'api repos/acme/widgets --jq .private' "${private}"
        run --separate-stderr agh "agh_set_host_fallback pr-status 'gh pr checks x --watch'; agh_required_checks"
        [ "${status}" -eq "${want}" ] || fail "${private}, ${message}: exit ${status}" "${stderr}"
        [ -z "${output}" ]
        [ "$(grep -c '^    gh pr checks x --watch$' <<<"${stderr}")" -eq "$((want / 3))" ] || fail "${stderr}"
    done <<CASES
3|true|${PLAN_403}
1|false|${PLAN_403}
1|true|gh: Resource not accessible by personal access token (HTTP 403)
1|true|gh: API rate limit exceeded for user ID 1. (HTTP 403)
1|true|gh: Server Error (HTTP 502)
CASES
}

@test "tier 2: a plan without rulesets stays an error for the required checks" {
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --rc 1 --stderr "${PLAN_403}" "${RULES_CALL}"
    stub_gh_respond 'api repos/acme/widgets --jq .private' true
    run agh 'agh_required_checks'
    [ "${status}" -eq 1 ]
}

@test "tier: an invalid config on main is an error, never tier 0 or 2" {
    main_config '{"github": {"tier": 7}}'
    push_setup
    stub_gh_respond '*' '[]'
    for call in agh_load_token 'agh_gh pr list' 'agh_gh pr create' agh_verify_main_rules agh_required_checks \
        'agh_push -u origin task/t-1-one'; do
        run agh "agh_set_host_fallback x 'host command'; ${call}"
        [ "${status}" -eq 1 ] || fail "${call}: exit ${status}" "${output}"
        assert_output_contains '"github.tier"'
        assert_output_lacks "host command"
    done
    [ ! -s "${STUB_GH_LOG}" ]
    [ ! -s "${STUB_GIT_LOG}" ]
}

@test "tier: comes from main, not from the branch or the working tree" {
    main_config '{"github": {"tier": 1}}'
    push_setup
    printf '{"github": {"tier": 2}}\n' > .agenticwork.json
    commit_all "raise the tier"
    run agh 'agh_push -u origin task/t-1-one'
    [ "${status}" -eq 3 ] || fail "${output}"
    [ ! -s "${STUB_GIT_LOG}" ]
}

# --- the fetch of a sync when main has settings for a newer reader (tpl-075) --------

# newer_main <json>: origin/main gets this config and a reader that knows pr.new_key. Local main and the
# checkout keep theirs, as before a sync. Call it on main, after fetch_setup.
newer_main() {
    git switch -q --detach
    mkdir -p scripts
    cp "${REPO_ROOT}/scripts/agent-config.sh" scripts/
    teach_reader scripts/agent-config.sh
    printf '%s\n' "$1" > .agenticwork.json
    commit_all "newer"
    git push -q --force "${BARE}" HEAD:refs/heads/main
    git update-ref refs/remotes/origin/main HEAD
    git switch -q main
}

# assert_no_token_used: neither gh nor any git process got one since watch_git, although git did run.
assert_no_token_used() {
    [ ! -s "${STUB_GH_LOG}" ] || fail "$1: gh was called:" "$(cat "${STUB_GH_LOG}")"
    grep -q ' fetch ' "${GIT_ENV_LOG}" || fail "$1: nothing was fetched"
    ! grep '^token=set' "${GIT_ENV_LOG}" || fail "$1: git got the token"
}

@test "sync fetch: tier 0 on origin/main loads no token, whatever local main says or lacks, also next to an unknown key" {
    main_config '{"github": {"tier": 2}}'
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    watch_git
    export GH_TOKEN=tok-good GITHUB_TOKEN=tok-good
    for local_main in there missing; do
        for config in '{"github": {"tier": 0}}' '{"github": {"tier": 0}, "pr": {"new_key": true}}' \
            '{"github": {"tier": 0, "new_key": 1}}' '{"pr": {"new_key": true, "max_open": 99}, "github": {"tier": 0.0}}'; do
            newer_main "${config}"
            [ "${local_main}" = there ] || { git switch -q --detach; git branch -q -m main parked; }
            : > "${GIT_ENV_LOG}"
            run agh "agh_set_host_fallback x 'host command'; agh_fetch origin"
            [ "${status}" -eq 3 ] || fail "${local_main}, ${config}: exit ${status}" "${output}"
            assert_output_contains "declares tier 0"
            assert_output_contains "    host command"
            assert_no_token_used "${local_main}, ${config}"
            [ "${local_main}" = there ] || { git branch -q -m parked main; git switch -q main; }
        done
    done
}

@test "sync fetch: no token in any unclear case, which stays an error" {
    main_config '{"github": {"tier": 2}}'
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    watch_git
    new='"pr": {"new_key": true}'
    # A tier that can't be read may be a newer way to say 0, and another version may say it anywhere.
    for config in "{${new}, \"github\": {\"tier\": \"none\"}}" "{${new}, \"github\": {\"tier\": \"0\"}}" \
        "{${new}, \"github\": {\"tier\": null}}" "{${new}, \"github\": {\"tier\": 3}}" "{${new}, \"github\": {\"tier\": 0.5}}" \
        "{${new}, \"github\": {\"tier\": false}}" "{${new}, \"github\": \"off\"}" "{${new}, \"github\": null}" "{${new}, \"github\": [0]}" \
        '{"version": 2, "security": {"tier": 0}}' '{"version": 2}' '{"version": 2, "github": {"tier": 2}}' \
        "{${new}, \"version\": \"2\"}" "{${new}, \"version\": \"1\"}" "{${new}, \"version\": null}" "{${new}, \"version\": 1.5}" \
        '{"github": {"tier": 2}, // new' '{"github": {"tier": 2}} {"github": {"tier": 0}}' '[]' ''; do
        newer_main "${config}"
        : > "${GIT_ENV_LOG}"
        run agh "agh_set_host_fallback x 'host command'; agh_fetch origin"
        [ "${status}" -eq 1 ] || fail "${config}: exit ${status}" "${output}"
        assert_output_contains "ERROR: refs/remotes/origin/main:.agenticwork.json"
        assert_no_token_used "${config}"
    done
    # A missing local main never means the default tier.
    newer_main "{${new}, \"github\": {\"tier\": 2}}"
    git switch -q --detach
    git branch -q -m main parked
    : > "${GIT_ENV_LOG}"
    run agh 'agh_fetch origin'
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains '"pr.new_key": unknown key'
    assert_no_token_used "no local main"
}

@test "sync fetch: local main at tier 0 or with settings that are invalid themselves loads no token" {
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    watch_git
    while IFS='|' read -r want config; do
        main_config "${config}"
        newer_main '{"pr": {"new_key": true}, "github": {"tier": 2}}'
        : > "${GIT_ENV_LOG}"
        run agh 'agh_fetch origin'
        [ "${status}" -eq "${want}" ] || fail "${config}: exit ${status}" "${output}"
        assert_no_token_used "${config}"
    done <<'CASES'
3|{"github": {"tier": 0}}
1|{"github": {"tier": 2}, "pr": {"typo": 1}}
1|{"github": {"tier": 9}}
CASES
}

@test "sync fetch: an unknown key loads no token while the reader on origin/main is this one, or there is none" {
    main_config '{"github": {"tier": 2}}'
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    watch_git
    for reader in same none; do
        git switch -q --detach main
        rm -rf scripts
        if [ "${reader}" = same ]; then mkdir scripts; cp "${REPO_ROOT}/scripts/agent-config.sh" scripts/; fi
        printf '{"pr": {"typo": 1}}\n' > .agenticwork.json
        commit_all "typo"
        git update-ref refs/remotes/origin/main HEAD
        git switch -q main
        : > "${GIT_ENV_LOG}"
        run agh 'agh_fetch origin'
        [ "${status}" -eq 1 ] || fail "${reader}: exit ${status}" "${output}"
        [ "${output}" = 'ERROR: refs/remotes/origin/main:.agenticwork.json: "pr.typo": unknown key' ] || fail "${reader}:" "${output}"
        assert_no_token_used "${reader}"
    done
}

@test "sync fetch: with a newer reader on origin/main the tier of local main allows the token, for this fetch only" {
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    stub_gh_respond '*' '[]'
    for config in '{}' '{"github": {"tier": 1}}' '{"github": {"tier": 2}}'; do
        main_config "${config}"
        git commit -q --allow-empty -m "same config" # main_config has nothing to commit the second time
        newer_main '{"version": 1, "pr": {"new_key": true}}'
        : > "${STUB_GH_LOG}"
        run agh 'agh_fetch origin; echo "fetched token=${_AGH_TOKEN:-none}"; agh_gh pr list || echo "read=$?"
            agh_load_token || echo "load=$? token=${_AGH_TOKEN:-none}"; agh_gh pr create || echo "write=$?"'
        [ "${status}" -eq 0 ] || fail "${config}: exit ${status}" "${output}"
        for want in "fetched token=none" "read=1" "load=1 token=none" "write=1"; do assert_output_contains "${want}"; done
        ! grep -v 'auth git-credential' "${STUB_GH_LOG}" || fail "${config}: gh was called with these settings"
    done
}

@test "sync fetch: a token is dropped after the fetch, because the settings may have changed with it" {
    main_config '{"github": {"tier": 2}}'
    fetch_setup
    printf 'GH_TOKEN=tok-good\n' > .env
    git switch -q --detach
    main_config '{"github": {"tier": 0}}'
    git push -q "${BARE}" HEAD:refs/heads/main
    git switch -q main
    stub_gh_respond '*' '[]'
    run agh 'agh_fetch origin; agh_gh pr list || echo "read=$?"'
    assert_output_contains "read=3"
    ! grep 'pr list' "${STUB_GH_LOG}" || fail "read with a token that main has just forbidden"
}

# --- helpers for PR recipes -------------------------------------------------------

@test "sh_quote: a quoted value survives a shell unchanged, with quotes, spaces, newlines or empty" {
    local -x value
    for value in "it's" "'" "''a'" 'two  words' '' '$HOME `id` "x" \n *' $'line 1\nline 2'; do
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

# --- declared merge gate (spec 0002 §4.4, spec 0003 §4.4) --------------------------

# gate_rules <pull_request rule>...: today's rules, with these instead of a bare pull_request rule.
gate_rules() { printf '%s\n' "$@" | jq -cs --argjson rest "$(rules non_fast_forward deletion checks)" '. + $rest'; }

@test "merge gate approval: the rules of the tracked main.json and approval-main.json verify silently" {
    main_config '{"github": {"merge_gate": "approval"}}'
    printf 'GH_TOKEN=tok\n' > .env
    # GitHub answers with the rules of all rulesets in one list, in any order.
    for files in "main approval-main" "approval-main main"; do
        tracked=()
        for name in ${files}; do tracked+=("${REPO_ROOT}/.github/rulesets/${name}.json"); done
        stub_gh_reset
        stub_gh_respond "${RULES_CALL}" "$(jq -cs 'map(.rules) | add' "${tracked[@]}")"
        run agh 'agh_verify_main_rules'
        [ "${status}" -eq 0 ] || fail "${files}: exit ${status}" "${output}"
        [ -z "${output}" ] || fail "${output}"
    done
    # Without the approval ruleset the same check fails, so main.json alone is not what passes.
    stub_gh_reset
    stub_gh_respond "${RULES_CALL}" "$(jq -c .rules "${REPO_ROOT}/.github/rulesets/main.json")"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
}

@test "merge gate approval: one rule must have the approval and both push settings, or the check exits 3 and names setup-github" {
    main_config '{"github": {"merge_gate": "approval"}}'
    printf 'GH_TOKEN=tok\n' > .env
    while IFS='|' read -r want case answer; do
        stub_gh_reset
        stub_gh_respond "${RULES_CALL}" "${answer}"
        run agh 'agh_set_host_fallback publish "git push -u origin task/x"; agh_verify_main_rules'
        [ "${status}" -eq "${want}" ] || fail "${case}: exit ${status}" "${output}"
        [ "${want}" -eq 3 ] || continue
        for text in "not verified" "dismiss_stale_reviews_on_push" "require_last_push_approval" "just setup-github"; do
            [[ "${output}" == *"${text}"* ]] || fail "${case}: no '${text}' in:" "${output}"
        done
        [ "$(grep -c '^    git push -u origin task/x$' <<<"${output}")" -eq 1 ] || fail "${case}: ${output}"
    done <<CASES
0|one approval|$(gate_rules "$(pull_request 1 true true)")
0|two approvals next to a weaker rule|$(gate_rules "$(pull_request 0 false false)" "$(pull_request 2 true true)")
3|no settings|$(rules pull_request non_fast_forward deletion checks)
3|no approval rule|$(gate_rules "$(pull_request 0 false false)")
3|0 approvals|$(gate_rules "$(pull_request 0 true true)")
3|stale approvals stay|$(gate_rules "$(pull_request 1 false true)")
3|last push not approved|$(gate_rules "$(pull_request 1 true false)")
3|spread over two rules|$(gate_rules "$(pull_request 1 true false)" "$(pull_request 1 false true)")
3|approvals and settings in different rules|$(gate_rules "$(pull_request 1 false false)" "$(pull_request 0 true true)")
3|values of the wrong type|$(gate_rules "$(pull_request '"1"' true true)" "$(pull_request 1 '"true"' true)")
CASES
}

@test "merge gate approval: today's rules are still required, and everything missing is named" {
    main_config '{"github": {"merge_gate": "approval"}}'
    printf 'GH_TOKEN=tok\n' > .env
    stub_gh_respond --once "${RULES_CALL}" "[$(pull_request 1 true true)]"
    stub_gh_respond "${RULES_CALL}" '[]'
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "missing: rule non_fast_forward, rule deletion, required check"
    assert_output_lacks "setup-github"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    assert_output_contains "missing: rule pull_request, rule non_fast_forward, rule deletion, required check"
    assert_output_contains "just setup-github"
}

@test "merge gate human, or none: only today's rules count, with or without the approval ruleset" {
    for config in '{}' '{"github": {"tier": 2}}' '{"github": {"merge_gate": "human"}}'; do
        main_config "${config}"
        printf 'GH_TOKEN=tok\n' > .env
        for answer in "$(gate_rules "$(pull_request 0 false false)")" \
            "$(gate_rules "$(pull_request 0 false false)" "$(pull_request 1 true true)")"; do
            stub_gh_reset
            stub_gh_respond "${RULES_CALL}" "${answer}"
            : > "${STUB_GH_LOG}"
            run agh 'agh_verify_main_rules'
            [ "${status}" -eq 0 ] || fail "${config}: exit ${status}" "${output}"
            [ -z "${output}" ] || fail "${output}"
            [ "$(cat "${STUB_GH_LOG}")" = "token=set api --paginate repos/acme/widgets/rules/branches/main" ] || fail "$(cat "${STUB_GH_LOG}")"
        done
    done
}

@test "merge gate: comes from main, and an invalid value there is an error" {
    main_config '{"github": {"merge_gate": "approval"}}'
    push_setup
    printf '{"github": {"merge_gate": "human"}}\n' > .agenticwork.json
    commit_all "lower the gate"
    stub_gh_respond "${RULES_CALL}" "$(rules pull_request non_fast_forward deletion checks)"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 3 ] || fail "exit ${status}" "${output}"
    git switch -q main
    main_config '{"github": {"merge_gate": "agent"}}'
    : > "${STUB_GH_LOG}"
    run agh 'agh_verify_main_rules'
    [ "${status}" -eq 1 ] || fail "exit ${status}" "${output}"
    assert_output_contains '"github.merge_gate"'
    [ ! -s "${STUB_GH_LOG}" ]
}
