#!/usr/bin/env bats
# scripts/captain.sh: the start, stop and status of a Captain run (spec 0004 §4.2, §4.6, §5; ADR-0015).
# GitHub is a local bare repository plus a fake `gh` that applies the script's real --jq filters.

bats_require_minimum_version 1.5.0

setup() {
    load test_helper
    command -v jq >/dev/null || skip "jq not installed"
    load stub-gh
    stub_gh_setup
    unset GH_TOKEN GITHUB_TOKEN GH_REPO GH_HOST AGENTIC_WORK_CONTAINER CDPATH

    HUB="${BATS_TEST_TMPDIR}/hub"
    CALLS="${HUB}/calls.log"
    REAL_JQ="$(command -v jq)"
    REAL_DATE="$(command -v date)"
    export HUB CALLS REAL_JQ REAL_DATE
    mkdir -p "${HUB}"
    : > "${CALLS}"
    echo '{"viewerPermission":"ADMIN"}' > "${HUB}/repo.json"
    echo '[]' > "${HUB}/prs.json"
    "${REAL_JQ}" -s 'map(.rules) | add' "${REPO_ROOT}/.github/rulesets/main.json" "${REPO_ROOT}/.github/rulesets/approval-main.json" > "${HUB}/rules.json"
    fake_gh
    host_tools

    export HOME="${BATS_TEST_TMPDIR}/home"
    mkdir -p "${HOME}"
    # The clone has GitHub's URL, and this rule of the user's configuration leads it to the local repository.
    export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/gitconfig"
    git config --file "${GIT_CONFIG_GLOBAL}" "url.${HUB}/widgets.git.insteadOf" https://github.com/acme/widgets

    SEED="${BATS_TEST_TMPDIR}/seed"
    git_init "${SEED}"
    mkdir "${SEED}/scripts"
    cp "${REPO_ROOT}/scripts/captain.sh" "${SEED}/scripts/"
    config true approval
    (cd "${SEED}" && commit_all "first")
    git clone -q --bare "${SEED}" "${HUB}/widgets.git"

    RUNS="${HOME}/.agenticwork/acme/widgets"
    CLONE="${RUNS}/main"
    RECORD="${RUNS}/captain-run"
    git clone -q https://github.com/acme/widgets "${CLONE}"
    cd "${BATS_TEST_TMPDIR}" || return 1
}

fake_gh() {
    cat > "${STUB_GH_DIR}/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
all="$*"
echo "${all//$'\n'/ }" >> "${CALLS}"
[ ! -e "${HUB}/gh-fails" ] || { cat "${HUB}/gh-fails" >&2; exit 1; }
filter=.
while [ "$#" -gt 0 ]; do [ "$1" != --jq ] || filter="$2"; shift; done
case "${all}" in
    "repo view acme/widgets --json viewerPermission "*) file=repo.json ;;
    "api --paginate repos/acme/widgets/rules/branches/main"*) file=rules.json ;;
    "pr list -R acme/widgets --state open "*) file=prs.json ;;
    *) echo "fake gh: no route for ${all}" >&2; exit 99 ;;
esac
"${REAL_JQ}" -rc "${filter}" "${HUB}/${file}"
STUB
    chmod +x "${STUB_GH_DIR}/bin/gh"
}

# The host may be macOS or Git Bash: no jq, no just, and nothing that only the GNU tools understand.
# `date` answers only +%s; a time in $HUB/now replaces the real one.
host_tools() {
    local tool
    for tool in jq just stat readlink realpath sha256sum tac; do
        printf '#!/bin/sh\necho "%s called" >&2\nexit 97\n' "${tool}" > "${STUB_GH_DIR}/bin/${tool}"
        chmod +x "${STUB_GH_DIR}/bin/${tool}"
    done
    cat > "${STUB_GH_DIR}/bin/date" <<'STUB'
#!/bin/sh
[ "$*" = +%s ] || { echo "date called with: $*" >&2; exit 97; }
cat "${HUB}/now" 2>/dev/null || exec "${REAL_DATE}" +%s
STUB
    chmod +x "${STUB_GH_DIR}/bin/date"
}

# config <allowed> <gate> [<gate path>...]: .agenticwork.json of the seed
config() {
    local allowed="$1" gate="$2"
    shift 2
    "${REAL_JQ}" -n --argjson a "${allowed}" --arg g "${gate}" \
        '{version: 1, pr: {gate_paths: $ARGS.positional}, github: {tier: 2, merge_gate: $g}, captain: {allowed: $a}}' \
        --args "$@" > "${SEED}/.agenticwork.json"
}

# push_main <message>: commit the seed and push it to GitHub's main
push_main() { (cd "${SEED}" && commit_all "$1" && git push -q "${HUB}/widgets.git" main); }

captain() { bash "${CLONE}/scripts/captain.sh" "$@"; }
start() { captain start "spec 0002 Phase 2" --workspace /e/dev/widgets "$@"; }
# started [<option>...]: start a run and set KEY
started() { KEY="$(start "$@" 2>/dev/null)" || fail "start failed"; }
now_is() { echo "$1" > "${HUB}/now"; }

# refused <text> <command>...: the command exits 1 and says why
refused() {
    local text="$1"
    shift
    run "$@"
    [ "${status}" -eq 1 ] || fail "expected exit 1, got ${status}: $*" "${output}"
    assert_output_contains "${text}"
}
assert_no_record() { [ ! -e "${RECORD}" ] || fail "there is a record:" "$(cat "${RECORD}")"; }
assert_no_gh() { [ ! -s "${CALLS}" ] || fail "gh was called:" "$(cat "${CALLS}")"; }
assert_active() {
    run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Mode: Captain"
}
assert_buddy() {
    run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Mode: Buddy"
}

# --- where it runs ---------------------------------------------------------------

@test "refuses every command in the container, before anything else" {
    export AGENTIC_WORK_CONTAINER=1
    for args in "start x --workspace /w" "stop --key x" status --help; do
        # shellcheck disable=SC2086 # several arguments
        refused "container" captain ${args}
    done
    assert_no_gh
    assert_no_record
}

@test "usage shows how to create the clone, from anywhere" {
    run bash "${SEED}/scripts/captain.sh" --help
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "git clone https://github.com/<owner>/<repo> ~/.agenticwork/<owner>/<repo>/main"
    refused "Usage" captain
    refused "Usage" captain frobnicate
}

@test "refuses outside its own clone, without running git there" {
    git -C "${SEED}" remote add origin https://github.com/acme/widgets
    # A checkout that the container can write to could name a program here, which git would run.
    git -C "${SEED}" config core.fsmonitor "touch ${BATS_TEST_TMPDIR}/pwned; false"
    for args in "start x --workspace /w" "stop --key x" status; do
        # shellcheck disable=SC2086 # several arguments
        refused "runs only from" bash "${SEED}/scripts/captain.sh" ${args}
        assert_output_contains "git clone https://github.com/"
    done
    [ ! -e "${BATS_TEST_TMPDIR}/pwned" ] || fail "git ran in the shared checkout"
    # Not the clone itself, but a worktree of it
    git -C "${CLONE}" worktree add -q "${RUNS}/plan" -b plan/x
    refused "runs only from" bash "${RUNS}/plan/scripts/captain.sh" status
    assert_no_gh
}

@test "refuses a link to the shared checkout, and a worktree of it, in the clone's place" {
    rm -rf "${CLONE}"
    git -C "${SEED}" remote add origin https://github.com/acme/widgets
    ln -s "${SEED}" "${CLONE}"
    refused "runs only from" captain status
    rm "${CLONE}"
    git -C "${SEED}" checkout -q -b other
    git -C "${SEED}" worktree add -q "${CLONE}" main
    refused "not a clone of its own" captain status
    # A link further up leads to a real clone, but not to one in this place.
    git -C "${SEED}" worktree remove "${CLONE}"
    git clone -q https://github.com/acme/widgets "${CLONE}"
    mkdir "${BATS_TEST_TMPDIR}/elsewhere"
    mv "${HOME}/.agenticwork/acme" "${BATS_TEST_TMPDIR}/elsewhere/acme"
    ln -s "${BATS_TEST_TMPDIR}/elsewhere/acme" "${HOME}/.agenticwork/acme"
    refused "runs only from" captain status
}

@test "accepts another spelling of HOME, and any current directory" {
    ln -s "${HOME}" "${BATS_TEST_TMPDIR}/home-link"
    for home in "${BATS_TEST_TMPDIR}/home-link" "${HOME}/" "${HOME}/../home"; do
        HOME="${home}" run captain status
        [ "${status}" -eq 0 ] || fail "HOME=${home}:" "${output}"
    done
    run bash "${BATS_TEST_TMPDIR}/home-link/.agenticwork/acme/widgets/main/scripts/captain.sh" status
    [ "${status}" -eq 0 ] || fail "${output}"
    cd "${CLONE}/scripts"
    run bash captain.sh status
    [ "${status}" -eq 0 ] || fail "${output}"
    HOME="" refused "HOME" captain status
}

@test "the caller's Git variables don't lead it to another repository" {
    GIT_DIR="${SEED}/.git" GIT_WORK_TREE="${SEED}" run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    git -C "${CLONE}" checkout -q -b other
    GIT_DIR="${SEED}/.git" GIT_WORK_TREE="${SEED}" refused "branch" captain status
}

@test "refuses another branch, a detached HEAD and local changes" {
    git -C "${CLONE}" checkout -q -b other
    refused "not on the branch main" start
    git -C "${CLONE}" checkout -q --detach main
    refused "not on the branch main" captain status
    git -C "${CLONE}" checkout -q main
    git -C "${CLONE}" config status.showUntrackedFiles no
    touch "${CLONE}/new"
    refused "local changes" start
    rm "${CLONE}/new"
    echo '# changed' >> "${CLONE}/scripts/captain.sh"
    refused "local changes" captain status
    git -C "${CLONE}" add -A
    refused "local changes" captain stop --key x
    assert_no_gh
    assert_no_record
}

@test "refuses commits on main that GitHub doesn't have" {
    echo '# mine' >> "${CLONE}/scripts/captain.sh"
    (cd "${CLONE}" && commit_all "local commit")
    refused "commits that GitHub's main doesn't have" captain status
    refused "commits that GitHub's main doesn't have" start
    # Also if a moved remote-tracking branch hides them until the fetch
    git -C "${CLONE}" update-ref refs/remotes/origin/main HEAD
    refused "commits that GitHub's main doesn't have" start
    assert_no_gh
    assert_no_record
}

@test "refuses an origin other than the repository of its path" {
    for url in https://github.com/acme/other https://github.com/acme https://gitlab.com/acme/widgets \
        git@github.com:acme/widgets.git https://github.com.evil.example/acme/widgets /srv/acme/widgets; do
        git -C "${CLONE}" remote set-url origin "${url}"
        refused "origin" captain status
    done
    git -C "${CLONE}" remote set-url origin https://someone:tok-secret@github.com/acme/widgets
    refused "origin" captain status
    assert_output_lacks "tok-secret"
    git -C "${CLONE}" remote remove origin
    refused "origin" captain status
}

@test "accepts the usual spellings of the origin" {
    for url in https://github.com/acme/widgets.git https://github.com/acme/widgets/ https://github.com/Acme/Widgets; do
        git -C "${CLONE}" remote set-url origin "${url}"
        run captain status
        [ "${status}" -eq 0 ] || fail "${url}:" "${output}"
    done
}

# --- update ----------------------------------------------------------------------

@test "start brings the clone to GitHub's main first, and reads the settings there" {
    config false approval
    push_main "not allowed any more"
    refused "captain.allowed" start
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${SEED}" rev-parse HEAD)" ]
    config true approval
    push_main "allowed again"
    started
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${SEED}" rev-parse HEAD)" ]
}

@test "an update that changes the script stops before anything else" {
    # The new version is longer at the start, so a script read bit by bit would go on at a wrong place.
    {
        echo '#!/usr/bin/env bash'
        for _ in $(seq 400); do echo "echo NEW-VERSION-RAN; touch '${BATS_TEST_TMPDIR}/ran'"; done
        tail -n +2 "${REPO_ROOT}/scripts/captain.sh"
    } > "${SEED}/scripts/captain.sh"
    push_main "new script"
    refused "run it again" start
    assert_output_lacks "NEW-VERSION-RAN"
    [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
    [ "$(git -C "${CLONE}" rev-parse HEAD)" = "$(git -C "${SEED}" rev-parse HEAD)" ]
    assert_no_gh
    assert_no_record
    [ ! -e "${RUNS}/captain-workspace" ]
    # The second call is the new version.
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "NEW-VERSION-RAN"
}

@test "the script is parsed as a whole, also if it is overwritten in place while it runs" {
    # git replaces the file, but an editor or a sync tool may write into it. The last gh call does that here.
    cat >> "${STUB_GH_DIR}/bin/gh" <<STUB
for _ in \$(seq 3000); do echo "touch '${BATS_TEST_TMPDIR}/ran'"; done > "${CLONE}/scripts/captain.sh"
STUB
    run captain status
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "Open agent PRs: none"
    [ "$(head -c 5 "${CLONE}/scripts/captain.sh")" = touch ] || fail "it was not overwritten"
    [ ! -e "${BATS_TEST_TMPDIR}/ran" ] || fail "it read on in the changed file"
}

@test "start refuses if GitHub can't be reached" {
    mv "${HUB}/widgets.git" "${HUB}/gone.git"
    refused "could not fetch" start
    assert_no_record
}

# --- start -----------------------------------------------------------------------

@test "start prints only the key on stdout and records the run" {
    now_is 1767139200
    run --separate-stderr start
    [ "${status}" -eq 0 ] || fail "${stderr}"
    [[ "${output}" =~ ^[0-9a-f]{32}$ ]] || fail "not a key: ${output}"
    first="${output}"
    [ "$(cat "${RECORD}")" = "version=1
key=${first}
scope=spec 0002 Phase 2
started=1767139200
ends=
complete=yes" ] || fail "$(cat "${RECORD}")"
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
    assert_active
    assert_output_contains "spec 0002 Phase 2"
    assert_output_contains "2025-12-31 00:00 UTC"
    assert_output_contains "no time limit"
    captain stop --key "${first}"
    started
    [ "${KEY}" != "${first}" ]
}

@test "start refuses if the project doesn't allow it, and names the key" {
    config false approval
    push_main "off"
    refused "captain.allowed" start
    git -C "${SEED}" rm -q .agenticwork.json
    push_main "no settings"
    refused "captain.allowed" start
    echo '{ "captain": { "allowed": "true" }, "github": { "merge_gate": "approval" } }' > "${SEED}/.agenticwork.json"
    push_main "a string"
    refused "captain.allowed" start
    echo '{ "captain": { "allowed": false, "allowed": true }, "github": { "merge_gate": "approval" } }' > "${SEED}/.agenticwork.json"
    push_main "twice"
    refused "more than once" start
    assert_no_record
}

@test "start refuses unless the merge gate is approval" {
    config true human
    push_main "human"
    refused "github.merge_gate" start
    echo '{ "captain": { "allowed": true } }' > "${SEED}/.agenticwork.json"
    push_main "default gate"
    refused "github.merge_gate" start
    assert_no_record
}

@test "a gate path called allowed or merge_gate isn't taken for the key" {
    config false approval allowed '"allowed": true' 'captain.allowed' merge_gate
    push_main "gate paths"
    refused "captain.allowed is false" start
    config true human merge_gate '"merge_gate": "approval"' approval
    push_main "gate paths"
    refused "github.merge_gate is human" start
    config true approval allowed merge_gate human
    push_main "gate paths"
    started
}

@test "a line break between a key and its value is read like any other space" {
    printf '{ "captain": { "allowed"\n:\n true },\n "github": { "merge_gate":\n "approval" } }\n' > "${SEED}/.agenticwork.json"
    push_main "line breaks"
    started
}

@test "start refuses without a qualifying approval rule on main" {
    rules="$(cat "${HUB}/rules.json")"
    approval='(.[] | select(.type == "pull_request" and .parameters.required_approving_review_count == 1).parameters)'
    for change in '[]' 'map(select(.type != "pull_request"))' "${approval}.required_approving_review_count = 0" \
        "${approval}.dismiss_stale_reviews_on_push = false" "${approval}.require_last_push_approval = false" \
        "${approval} |= del(.require_last_push_approval)" "${approval}.required_approving_review_count = \"1\"" \
        "${approval}.dismiss_stale_reviews_on_push = false | . + [{type: \"pull_request\", parameters: {required_approving_review_count: 0, dismiss_stale_reviews_on_push: true, require_last_push_approval: true}}]"; do
        "${REAL_JQ}" "${change}" <<<"${rules}" > "${HUB}/rules.json"
        refused "setup-github" start
    done
    echo '{"message":"Not Found"}' > "${HUB}/rules.json"
    refused "branch rules" start
    assert_no_record
}

@test "start refuses a login without admin rights, and a failing gh" {
    for role in WRITE MAINTAIN null; do
        "${REAL_JQ}" -n --arg r "${role}" '{viewerPermission: (if $r == "null" then null else $r end)}' > "${HUB}/repo.json"
        refused "admin" start
    done
    echo 'gh: Bad credentials (HTTP 401)' > "${HUB}/gh-fails"
    refused "Bad credentials" start
    assert_no_record
}

@test "start refuses a missing, empty or repeated scope, and one with a line break" {
    refused "scope" captain start --workspace /w
    for scope in "" "   " $'\t'; do
        refused "scope" captain start "${scope}" --workspace /w
    done
    for scope in $'spec 1\nkey=0' $'spec 1\rx' $'a\x1b[2Jb'; do
        refused "one line" captain start "${scope}" --workspace /w
    done
    refused "one scope" captain start "spec 1" "spec 2" --workspace /w
    assert_no_record
}

@test "the scope is only text: equal signs, quotes and shell syntax come back unchanged" {
    # shellcheck disable=SC2016 # literal shell code
    for scope in 'a=b=c' '=' 'key=0' '$(touch pwned)`touch pwned`' "it's \"quoted\"; \\n * %s" ' spaces  ' 'Größe – 日本語'; do
        captain start "${scope}" --workspace /w --replace 2>/dev/null
        run captain status
        [ "${status}" -eq 0 ] || fail "${output}"
        assert_output_contains "Scope: ${scope}"
        [ "$(grep -c '^Scope: ' <<<"${output}")" -eq 1 ]
    done
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
}

@test "start needs an absolute workspace path, and keeps it as it was given" {
    refused "--workspace" captain start x
    for path in "" widgets ./x -x e:x $'/a\nb'; do
        refused "--workspace" captain start x --workspace "${path}"
    done
    refused "--workspace" captain start x --workspace
    assert_no_record
    for path in 'e:\dev\My Widgets' E:/dev/widgets '\\wsl.localhost\Ubuntu\home\x' /e/dev/x=y; do
        captain start x --workspace "${path}" --replace 2>/dev/null
        [ "$(cat "${RUNS}/captain-workspace")" = "${path}" ] || fail "${path}"
    done
}

@test "start refuses while a run is active, shows it, and --replace ends it" {
    started
    old="${KEY}"
    refused "--replace" start
    assert_output_contains "spec 0002 Phase 2"
    assert_output_lacks "${old}"
    started --replace
    [ "${KEY}" != "${old}" ]
    refused "key" captain stop --key "${old}"
    assert_active
    captain stop --key "${KEY}"
    assert_buddy
}

@test "a refused --replace leaves the old run as it was" {
    started
    echo '[]' > "${HUB}/rules.json"
    refused "setup-github" start --replace
    captain stop --key "${KEY}"
}

@test "refuses unknown options and options without a value" {
    for args in "start x --workspace /w --force" "start x --workspace /w --hours" "stop --key" "stop --key x y" "status x" "stop x"; do
        # shellcheck disable=SC2086 # several arguments
        refused "Usage" captain ${args}
    done
    assert_no_record
}

# --- time limit ------------------------------------------------------------------

@test "--hours accepts whole numbers from 1 and nothing else" {
    for hours in 0 00 -1 1.5 1,5 text "" " 1" 1h 0x10 1e3 +1; do
        refused "--hours" start --hours "${hours}"
    done
    # Too large, also after it would have wrapped around in 64 bits
    for hours in 87601 18446744073709551617 99999999999999999999999999; do
        refused "--hours" start --hours "${hours}"
    done
    assert_no_record
    now_is 1000000000
    while read -r hours seconds; do
        started --hours "${hours}" --replace
        grep -qx "ends=$((1000000000 + seconds))" "${RECORD}" || fail "${hours}: $(cat "${RECORD}")"
    done <<<'1 3600
08 28800
010 36000
00000000000000000000009 32400
87600 315360000'
}

@test "with --hours the run is over afterwards, and status says so" {
    now_is 1000000000
    started --hours 2
    now_is 1000007199
    assert_active
    assert_output_contains "2001-09-09 03:46 UTC"
    refused "--replace" start
    now_is 1000007200
    assert_buddy
    assert_output_contains "time limit"
    assert_output_contains "spec 0002 Phase 2"
    # A new run needs no --replace.
    started
    assert_active
}

@test "without --hours a run never ends by itself" {
    now_is 1000000000
    started
    now_is 9000000000
    assert_active
}

@test "stop with the right key also clears a run that is over" {
    now_is 1000000000
    started --hours 1
    now_is 2000000000
    refused "key" captain stop --key 00000000000000000000000000000000
    run captain stop --key "${KEY}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "already over"
    assert_no_record
}

@test "the times shown are right, also around leap days" {
    started
    for epoch in 951782400 951868799 951868800 1709164800 1709251200 1735689599 4107542399 4107542400 10000000000; do
        sed -i "s/^started=.*/started=${epoch}/" "${RECORD}"
        run captain status
        assert_output_contains "Started: $("${REAL_DATE}" -u -d "@${epoch}" '+%Y-%m-%d %H:%M UTC')"
    done
}

# --- stop and status -------------------------------------------------------------

@test "stop refuses a missing or wrong key, and a second stop" {
    started
    refused "--key" captain stop
    refused "--key" captain stop --key ""
    for key in x "${KEY}0" "${KEY%?}" '*' "$(tr a-f A-F <<<"${KEY}")x" 00000000000000000000000000000000; do
        refused "key" captain stop --key "${key}"
        assert_output_lacks "${KEY}"
    done
    assert_active
    run captain stop --key "${KEY}"
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_no_record
    refused "no active run" captain stop --key "${KEY}"
}

@test "the workspace path survives the end of a run" {
    started
    captain stop --key "${KEY}"
    [ "$(cat "${RUNS}/captain-workspace")" = /e/dev/widgets ]
}

@test "status never prints the key" {
    now_is 1000000000
    started --hours 1
    for now in 1000000000 2000000000; do
        now_is "${now}"
        run captain status
        [ "${status}" -eq 0 ] || fail "${output}"
        assert_output_lacks "${KEY}"
    done
    sed -i 's/^complete=yes$/complete=/' "${RECORD}"
    run captain status
    assert_output_lacks "${KEY}"
}

@test "status shows whether the project allows a run" {
    assert_buddy
    assert_output_contains "Allowed by the project: yes"
    config false approval
    push_main "off"
    git -C "${CLONE}" pull -q --ff-only
    assert_buddy
    assert_output_contains "Allowed by the project: no"
    assert_output_contains "captain.allowed"
}

@test "status lists the open agent PRs of this repository only" {
    assert_buddy
    assert_output_contains "Open agent PRs: none"
    cat > "${HUB}/prs.json" <<'JSON'
[{"number": 7, "headRefName": "task/010-x", "isDraft": false, "isCrossRepository": false},
 {"number": 8, "headRefName": "plan/y", "isDraft": true, "isCrossRepository": false},
 {"number": 9, "headRefName": "task/011-z", "isDraft": false, "isCrossRepository": true},
 {"number": 10, "headRefName": "dependabot/npm/a", "isDraft": false, "isCrossRepository": false}]
JSON
    assert_buddy
    assert_output_contains "#7 task/010-x (ready)"
    assert_output_contains "#8 plan/y (draft)"
    assert_output_lacks "#9"
    assert_output_lacks "#10"
}

@test "status still shows the run if GitHub can't be asked, but exits 1" {
    started
    echo 'gh: error connecting to api.github.com' > "${HUB}/gh-fails"
    refused "Mode: Captain" captain status
    assert_output_contains "Open agent PRs: unknown"
    assert_output_contains "error connecting"
}

# --- the record ------------------------------------------------------------------

@test "a damaged or incomplete record is no active run, and its key is refused" {
    started --hours 5
    cp "${RECORD}" good
    damaged() {
        run captain status
        [ "${status}" -eq 0 ] || fail "$1: ${output}"
        assert_output_contains "Mode: Buddy" || fail "$1"
        assert_output_contains "damaged" || fail "$1"
        assert_output_lacks "${KEY}"
        refused "damaged" captain stop --key "${KEY}"
    }
    for n in 0 1 2 3 4 5; do
        head -n "${n}" good > "${RECORD}"
        damaged "only ${n} lines"
    done
    for edit in '$d' '1s/1/2/' '2d' '2s/.$//' '2s/.$/g/' '2p' '3s/=.*/=/' '3d' '4s/=.*/=/' '4s/=/=0/' '4s/=.*/=x/' \
        '4s/=/=a[$(touch pwned)]/' '5s/=.*/=08/' '5s/=.*/=99999999999999999999/' '5s/=.*/=1/' '5d' \
        '4s/=.*/=99999999999999999999/; 5s/=.*/=/' '6s/yes/no/' '$a more=1' 's/^/ /'; do
        sed "${edit}" good > "${RECORD}"
        damaged "${edit}"
    done
    printf '%s' "$(cat good)" > "${RECORD}" # cut off before the last line break
    damaged "no line break at the end"
    { cat good; printf 'more'; } > "${RECORD}"
    damaged "text after the end"
    ln -sf "${PWD}/good" "${RECORD}"
    damaged "a link"
    [ ! -e pwned ] && [ ! -e "${CLONE}/pwned" ]
    # A new run may start without --replace, and says what it found.
    run start
    [ "${status}" -eq 0 ] || fail "${output}"
    assert_output_contains "damaged"
    [ ! -L "${RECORD}" ]
    assert_active
}

@test "a folder in the record's place stops start without a run" {
    mkdir "${RECORD}"
    refused "captain-run" start
    [ -z "$(ls -A "${RECORD}")" ]
}

@test "the record and the workspace path are only the user's from the start, and replaced in one step" {
    # Log the mode of each new file at the moment it is moved to its place.
    cat > "${STUB_GH_DIR}/bin/mv" <<STUB
#!/usr/bin/env bash
for f; do case "\${f}" in -*) ;; *) ls -ln "\${f}" 2>/dev/null | cut -c1-10 >> "${BATS_TEST_TMPDIR}/modes"; break ;; esac; done
exec /bin/mv "\$@"
STUB
    printf '#!/bin/sh\necho "chmod called" >&2\nexit 97\n' > "${STUB_GH_DIR}/bin/chmod"
    /bin/chmod +x "${STUB_GH_DIR}/bin/mv" "${STUB_GH_DIR}/bin/chmod"
    umask 000
    started
    started --replace
    [ "$(sort -u modes)" = "-rw-------" ] || fail "$(cat modes)"
    [ "$(wc -l < modes)" -eq 4 ]
    for file in "${RECORD}" "${RUNS}/captain-workspace"; do
        [ "$(find "${file}" -perm 600)" = "${file}" ] || fail "$(ls -l "${file}")"
    done
    # Nothing temporary is left.
    [ "$(ls -A "${RUNS}")" = "captain-run
captain-workspace
main" ] || fail "$(ls -A "${RUNS}")"
}

@test "a failed write leaves the old run and no temporary file" {
    started
    printf '#!/bin/sh\nexit 1\n' > "${STUB_GH_DIR}/bin/mv"
    chmod +x "${STUB_GH_DIR}/bin/mv"
    refused "could not write" start --replace
    rm "${STUB_GH_DIR}/bin/mv"
    [ "$(ls -A "${RUNS}")" = "captain-run
captain-workspace
main" ] || fail "$(ls -A "${RUNS}")"
    captain stop --key "${KEY}"
}

@test "nothing is ever written to GitHub" {
    started
    captain status >/dev/null
    captain stop --key "${KEY}"
    run grep -vE '^(repo view|api --paginate repos/acme/widgets/rules/branches/main --jq|pr list) ?' "${CALLS}"
    [ -z "${output}" ] || fail "${output}"
}
