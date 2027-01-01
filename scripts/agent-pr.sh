#!/usr/bin/env bash
# Pull-request helpers for the agent recipes (spec 0001 §4.3, §4.10; ADR-0012 Decisions 1, 2, 4 and 8).
# Called by `just publish`, `just pr-status` and `just close-superseded` in the worktree of the branch
# they are about.
#
#   agent-pr.sh publish [<id>]              verify, run the gate unless its pass is recorded (agent-gate.sh),
#                                           push the branch, open or refresh its draft PR
#   agent-pr.sh pr-status [<id>] [<minutes>]
#                                           watch the CI of the pushed HEAD; mark the PR ready on green,
#                                           unless pr.ready_on_green is false. At tier 1 that step is
#                                           left to the host (exit 3)
#   agent-pr.sh close-superseded <id> <pr>  close a PR that the task file names, pointing at the task's PR
#
# Defaults and extra gate paths come from .agenticwork.json on main (spec 0003 §4.1), never from the branch.
# None of them writes or commits task state. The envelope ([PR:...] or [CI:...]) is the only output on
# stdout.
# Exit codes are the shared ones of agent-github.sh: 0 success, 1 error, 3 needs host.
set -euo pipefail

# shellcheck source=scripts/agent-github.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-github.sh"
# shellcheck source=scripts/agent-config.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-config.sh"
# shellcheck source=scripts/agent-gate.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-gate.sh"

die() { printf 'ERROR: %s\n' "$*" >&2; exit "${AGH_ERROR}"; }
info() { printf '==> %s\n' "$*" >&2; }

# --- branch and task -------------------------------------------------------------

# Change to the root of the current checkout and set BRANCH.
BRANCH=""
load_branch() {
    local top
    top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git checkout."
    cd "${top}"
    BRANCH="$(git symbolic-ref --quiet --short HEAD)" || die "detached HEAD: check out your task/*, plan/* or fix/* branch."
    [[ "${BRANCH}" =~ ^(task|plan|fix)/ ]] || die "'${BRANCH}' is not a task/*, plan/* or fix/* branch: agents publish only those, never main."
}

# Set TASK (JSON) to task <id> of this checkout. A task/* branch must belong to that task.
TASK=""
load_task() {
    local id="$1" list owner
    list="$(taskmd -d tasks --worktree-scope isolated list --format json)" || die "taskmd could not read tasks/."
    TASK="$(jq -c --arg id "${id}" '[.[] | select(.id == $id)][0] // empty' <<<"${list}")"
    [ -n "${TASK}" ] || die "no task with id '${id}' in this checkout."
    [[ "${BRANCH}" == task/* ]] || return 0
    # The longest matching id owns the branch, as in agent-flow.sh.
    owner="$(jq -r --arg branch "${BRANCH}" \
        'map(.id | select(. as $id | $branch | startswith("task/\($id)-"))) | max_by(length) // ""' <<<"${list}")"
    [ "${owner}" = "${id}" ] || die "'${BRANCH}' is not a branch of task ${id}."
}

task_get() { jq -r "$1" <<<"${TASK}"; }
task_path() { printf 'tasks/%s\n' "$(task_get .file_path)"; }

# --- PR title and body -----------------------------------------------------------

# Files whose change can weaken the checks that run on the PR, or that steer the agents (spec 0001 §4.7), and every file
# that a Captain may not merge (spec 0004 §4.5). Always listed; a project adds its own with pr.gate_paths.
# GATE_PATHS, AGENT_FILES and matching_files are the same as in scripts/captain.sh; tests/captain.bats compares them.
# An entry stands for the file or folder at this place itself and for everything in it.
GATE_PATHS="justfile
template.just
scripts
tests
.github
.githooks
.agenticwork.json
.devcontainer
.devcontainer.json
base-image/guards"

# Rules and settings that a CLI loads, as names of files and folders. They count in every folder, because CLIs also load
# them from subfolders.
AGENT_FILES="AGENTS.md
AGENTS.override.md
CLAUDE.md
CLAUDE.local.md
GEMINI.md
.claude
.codex
.gemini
.mcp.json
.agents
.agent
_agents
_agent"

# matching_files <paths> <names> [skills-exempt]: print the files of stdin, one per line, that
#   - are one of the paths, are in one, or stand in the place of a folder above one, as a link would, or
#   - have one of the names as a file or folder anywhere in their path. With skills-exempt, the folder .agents at the
#     root doesn't count for a file inside .agents/skills/<name>/, unless the name is captain.
# Upper and lower case count as the same, because the file systems of macOS and Windows ignore it. Only the exemption
# needs its exact spelling. One awk reads everything, because Git Bash starts processes slowly.
matching_files() {
    WANTED="$1" NAMES="$2" EXEMPT="${3:-}" LC_ALL=C awk '
        BEGIN {
            count = split(tolower(ENVIRON["WANTED"]), wanted, "\n")
            n = split(tolower(ENVIRON["NAMES"]), list, "\n")
            for (i = 1; i <= n; i++) names[list[i]] = 1
        }
        $0 == "" { next }
        {
            file = tolower($0)
            for (i = 1; i <= count; i++) {
                if (wanted[i] == "") continue
                if (file == wanted[i] || index(file, wanted[i] "/") == 1 || index(wanted[i], file "/") == 1) { print; next }
            }
            parts = split($0, part, "/")
            skill = parts > 3 && part[1] == ".agents" && part[2] == "skills" && tolower(part[3]) != "captain"
            for (i = (ENVIRON["EXEMPT"] == "skills-exempt" && skill) ? 2 : 1; i <= parts; i++)
                if (tolower(part[i]) in names) { print; next }
        }'
}

# changed_files [<path>...]: print the files that this branch changed since it left main (three dots), from commits
# only, one per line; with paths, only those at or below one. Without rename detection, a moved file is listed under its
# old path as well. -z keeps git from quoting names. A line break in a name becomes \001, which no path of the
# configuration can have.
changed_files() {
    # Literal: a path like `:(exclude)scripts` or `*` is a file name, not a pattern.
    git --literal-pathspecs diff --name-only --no-renames -z --no-ext-diff --ignore-submodules=none origin/main...HEAD -- "$@" \
        | LC_ALL=C tr '\n\000' '\001\n'
}

# gate_changes: print the changed files that are gate changes, one per line, with ? for control characters. The entries
# of pr.gate_paths are plain paths from the root, in the case they are written in.
gate_changes() {
    local configured builtin own="" paths
    configured="$(agc_get pr.gate_paths)" || return
    builtin="$(changed_files | matching_files "${GATE_PATHS}" "${AGENT_FILES}")" || die "could not compare ${BRANCH} with origin/main."
    if [ -n "${configured}" ]; then
        mapfile -t paths <<<"${configured}"
        own="$(changed_files "${paths[@]}")" || die "could not compare ${BRANCH} with origin/main."
    fi
    printf '%s\n' "${builtin}" "${own}" | LC_ALL=C sort -u | LC_ALL=C sed '/^$/d' | LC_ALL=C tr '\001-\011\013-\037\177' '[?*]' \
        || die "could not list the gate changes of ${BRANCH}."
}

# as_code <text of one line>: print it as Markdown code, in which nothing is a mention, a link or formatting. The
# fence has to be longer than any row of backticks in the text.
# The same function as in scripts/captain.sh; tests/agent-pr-publish.bats compares them.
as_code() {
    local fence='`' pad=""
    while :; do
        case "$1" in *"${fence}"*) fence="${fence}\`" ;; *) break ;; esac
    done
    # Markdown removes one space on each side again.
    case "$1" in *'`'* | ' '* | *' ') pad=" " ;; esac
    printf '%s%s%s%s%s\n' "${fence}" "${pad}" "$1" "${pad}" "${fence}"
}

# file_name <path>: print it as Markdown code. Only a name with a backtick needs as_code, which would also add spaces to
# a name that starts or ends with one.
file_name() {
    # shellcheck disable=SC2016 # Markdown backticks
    case "$1" in *'`'*) as_code "$1" ;; *) printf '`%s`\n' "$1" ;; esac
}

# link <repo or empty> <commit> <text> <path>: a Markdown link that outlives the branch.
link() {
    if [ -n "$1" ]; then
        printf '[%s](https://github.com/%s/blob/%s/%s)' "$3" "$1" "$2" "${4// /%20}"
    else
        printf '%s (%s)' "$3" "$(file_name "$4")"
    fi
}

# First spec the task file mentions that exists; the 0000 template is not one.
task_spec() {
    local spec
    while IFS= read -r spec; do
        if [ "${spec}" != docs/specs/0000-template.md ] && [ -f "${spec}" ]; then
            printf '%s\n' "${spec}"
            return 0
        fi
    done < <(grep -oE 'docs/specs/[0-9]{4}-[A-Za-z0-9._-]+\.md' "$1" || true)
}

# One list item per Reviewer verdict in the worklog, shortened to 500 characters.
review_rounds() {
    local worklog rounds=""
    worklog="$(dirname "$1")/.worklogs/$2.md"
    if [ -f "${worklog}" ]; then
        rounds="$(jq -Rr 'capture("^Reviewer \\((?<round>Round [0-9]+/3)\\): (?<text>[^\r]*)")
            | "- \(.round): \(if (.text | length) > 500 then .text[:499] + "…" else .text end)"' "${worklog}")"
    fi
    printf '%s\n' "${rounds:-No review rounds recorded.}"
}

# pr_body <repo or empty> [<id>]
pr_body() {
    local repo="$1" id="${2:-}" sha file spec gates
    sha="$(git rev-parse HEAD)"
    if [ -n "${id}" ]; then
        file="$(task_path)"
        spec="$(task_spec "${file}")"
        printf '## Task\n\n- Task: %s\n' "$(link "${repo}" "${sha}" "${id}" "${file}")"
        if [ -n "${spec}" ]; then spec="$(link "${repo}" "${sha}" "$(basename "${spec}" .md)" "${spec}")"; fi
        printf -- '- Spec: %s\n\n## Review rounds\n\n%s\n' "${spec:-none}" "$(review_rounds "${file}" "${id}")"
    else
        printf '## Commits\n\n%s\n' "$(git log --reverse --first-parent --format='- %s' origin/main..HEAD)"
    fi
    gates="$(gate_changes)" || exit "$?"
    printf '\n## Gate changes\n\n'
    if [ -n "${gates}" ]; then
        printf 'These files decide what the checks on this PR verify, or steer the agents. Review them closely:\n\n'
        while IFS= read -r file; do
            printf -- '- %s\n' "$(file_name "${file}")"
        done <<<"${gates}"
    else
        printf 'none\n'
    fi
}

# --- publish ---------------------------------------------------------------------

uncommitted() { git -c core.quotePath=false status --porcelain --untracked-files=all; }

cmd_publish() {
    [ "$#" -le 1 ] || die "usage: agent-pr.sh publish [<id>]"
    local id="${1:-}" head title body changes repo url rc=0
    load_branch
    if [ -n "${id}" ]; then
        load_task "${id}"
    elif [[ "${BRANCH}" == task/* ]]; then
        die "a task branch needs its task id, usage: just publish <id>"
    fi
    if [[ "${BRANCH}" == task/* ]] && [ "$(task_get '.status == "completed" and any(.tags[]?; . == "approved")')" != true ]; then
        die "task ${id} is not completed with the approved tag. After [REVIEW:APPROVED], run: just record-verdict ${id} complete"
    fi
    head="$(git rev-parse HEAD)"
    changes="$(uncommitted)"
    [ -z "${changes}" ] || die "the working tree is not clean, so the PR would not match it:
${changes}"
    git rev-parse --verify --quiet 'refs/remotes/origin/main^{commit}' >/dev/null || die "origin/main is not known here. Run: just sync-main"
    title="$(git log --reverse --first-parent --format=%s origin/main..HEAD)"
    [ -n "${title}" ] || die "${BRANCH} has no commits that origin/main does not have."
    title="${title%%$'\n'*}"
    [ -z "${id}" ] || title="$(task_get .title)"

    # Without a token origin may use SSH, which is fine for the host. The body then has no links.
    repo="$(agh_origin_repo 2>/dev/null)" || repo=""
    body="$(pr_body "${repo}" "${id}")" || exit "$?"
    agh_set_host_fallback publish "git push -u origin ${BRANCH}" \
        "gh pr create --draft --base main --head ${BRANCH} --title $(agh_sh_quote "${title}") --body $(agh_sh_quote "${body}")"
    agh_verify_main_rules # token, HTTPS origin and branch rules, in this order

    require_gate "${id}"
    [ "$(git rev-parse HEAD)" = "${head}" ] || die "HEAD moved meanwhile: nothing was pushed. Run just publish again."

    agh_push -u origin "${BRANCH}"
    url="$(create_or_refresh_pr "${repo}" "${title}" "${body}")" || rc=$?
    if [ "${rc}" -ne 0 ]; then
        info "${BRANCH} is already pushed; only its PR is missing or outdated. Run just publish again to finish."
        exit "${rc}"
    fi
    printf '[PR:OPENED] task=%s branch=%s pr=%s\n' "${id:--}" "${BRANCH}" "${url}"
}

# require_gate [<id>]: rely on the recorded pass of the gate (after a review that changed nothing, or an
# earlier publish that failed later), or run it.
require_gate() {
    local gate commit file since changes
    local -a own=()
    gate="$(agg_recipe)"
    # Only on the task's own branch do later commits of its task state leave the code as it was reviewed.
    if [[ "${BRANCH}" == task/* ]]; then
        file="$(task_path)"
        own=("${file}" "$(dirname "${file}")/.worklogs/$1.md")
    fi
    if commit="$(agg_passed "${gate}" "${own[@]}")"; then
        since="nothing but the state of task $1 changed since"
        [ "${commit}" != "$(git rev-parse HEAD)" ] || since="this is HEAD"
        info "Skipping the gate: just ${gate} passed at ${commit}, and ${since}. Running just validate-tasks."
        just validate-tasks >&2 || die "just validate-tasks failed: nothing was pushed."
        return
    fi
    agg_run "${gate}" >/dev/null || die "the gate did not pass: nothing was pushed."
    changes="$(uncommitted)"
    [ -z "${changes}" ] || die "files changed while the gate ran: nothing was pushed. Commit, remove or ignore them:
${changes}"
}

# Print the URL of the branch's open PR, after giving it <body>, or of a new draft PR.
create_or_refresh_pr() {
    local repo="$1" title="$2" body="$3" url
    url="$(agh_open_pr "${repo}" "${BRANCH}")" || return
    url="${url#* }" # without the draft state
    if [ -n "${url}" ]; then
        info "Reusing ${url} and refreshing its body."
        # Not `gh pr edit`: it also asks for the organization of requested team reviewers, which a classic
        # token may read only with read:org. -f passes the body literally; -F would interpret a leading @.
        agh_gh api -X PATCH "repos/${repo}/pulls/${url##*/}" --silent -f "body=${body}" >&2 || return
    else
        url="$(agh_gh pr create -R "${repo}" --draft --base main --head "${BRANCH}" --title "${title}" --body "${body}")" || return
        url="$(grep -oE 'https://[^[:space:]]+/pull/[0-9]+' <<<"${url}" | tail -n 1)" || die "gh pr create printed no PR URL."
    fi
    printf '%s\n' "${url}"
}

# --- pr-status -------------------------------------------------------------------

POLL_STEP=30       # seconds that one poll stands for
STARTUP_LIMIT=180  # how long the checks of a new head may take to appear
LOG_LINES=60       # lines shown per failed job

# Tests set AGENT_PR_POLL_SECONDS=0. The limits count polls, so they still hold then.
poll_pause() { sleep "${AGENT_PR_POLL_SECONDS:-${POLL_STEP}}"; }

# judge_pr <head> <required checks>: turn the answer of `gh pr view` (stdin) into
#   {verdict: closed|conflict|red|green|wait, startup, reason, draft, state, failed: [{name, url, run}]}
# `startup` marks a wait for the first checks of <head>. Results of any other commit are never used.
judge_pr() {
    jq -ce --arg head "$1" --arg required "$2" '
        def result:
            if .__typename == "StatusContext" then
                if .state == "SUCCESS" then "pass" elif .state | IN("PENDING", "EXPECTED") then "pending" else "fail" end
            elif .status != "COMPLETED" then "pending"
            elif .conclusion | IN("SUCCESS", "SKIPPED", "NEUTRAL") then "pass"
            else "fail" end;
        # A rerun is listed next to the result it replaces. While queued, it has no (or a zero) start time.
        def started: (.startedAt // "") | if . == "" or startswith("0001-") then "9999" else . end;
        def names: map(.name) | join("; ");

        ([(.statusCheckRollup // []) | to_entries[] | .key as $i | .value | {
                i: $i, result: result, started: started, workflow: (.workflowName // ""),
                name: ((.name // .context) | gsub("[[:cntrl:]]"; " ")),
                url: (.detailsUrl // .targetUrl // "")
            } | .run = ((.url | capture("^https://github\\.com/[^/]+/[^/]+/actions/runs/(?<id>[0-9]+)") | .id) // null)]
            | group_by([.workflow, .name]) | map(max_by(.started)) | sort_by(.i)) as $checks
        | ($checks | map(select(.result == "fail"))) as $failed
        | ($checks | map(select(.result == "pending"))) as $pending
        | (($required | split("\n") | map(select(. != ""))) - ($checks | map(.name))) as $missing
        | ($failed | map(.run) | map(select(. != null))) as $failed_runs
        | {draft: .isDraft, state: .state, startup: false, reason: "", failed: []} + (
            if .state != "OPEN" then {verdict: "closed"}
            elif .headRefOid != $head then
                {verdict: "wait", startup: true, reason: "the head of the PR is \(.headRefOid[:7]), not the local \($head[:7])"}
            elif .mergeable == "CONFLICTING" then {verdict: "conflict"}
            elif $checks == [] then {verdict: "wait", startup: true, reason: "no checks started"}
            # GitHub serves the logs of a run only once the whole run has ended.
            elif $failed != [] then {
                verdict: (if any($pending[]; .run as $r | $r != null and any($failed_runs[]; . == $r)) then "wait" else "red" end),
                reason: "failed: \($failed | names); waiting for the rest of the run", failed: $failed}
            elif $pending == [] and $missing == [] and .mergeable == "MERGEABLE" then {verdict: "green"}
            else {verdict: "wait", reason: ([
                (if $pending != [] then "running: \($pending | names)" else empty end),
                (if $missing != [] then "required but not started: \($missing | join("; "))" else empty end),
                (if .mergeable != "MERGEABLE" then "mergeability is \(.mergeable)" else empty end)] | join(", "))}
            end)' 2>/dev/null
}

cmd_pr_status() {
    [ "$#" -le 2 ] || die "usage: agent-pr.sh pr-status [<id>] [<minutes>]"
    local id="${1:-}" minutes="${2:-}" ready_on_green watch tier
    local repo required url about json judged="" verdict reason="" last="" waited=0 rc
    [[ "${minutes:-1}" =~ ^[1-9][0-9]{0,3}$ ]] || die "'${minutes}' is not a number of minutes."
    load_branch
    if [ -n "${id}" ]; then
        load_task "${id}"
    elif [[ "${BRANCH}" == task/* ]]; then
        die "a task branch needs its task id, usage: just pr-status <id>"
    fi

    [ -n "${minutes}" ] || minutes="$(agc_get pr.ci_timeout_minutes)" || exit "$?"
    ready_on_green="$(agc_get pr.ready_on_green)" || exit "$?"

    watch="gh pr checks ${BRANCH} --watch"
    [ "${ready_on_green}" = false ] || watch+=" && gh pr ready ${BRANCH}"
    agh_set_host_fallback pr-status "${watch}"
    required="$(agh_required_checks)" || exit "$?" # token first, then an HTTPS origin
    repo="$(agh_origin_repo)" || exit "$?"
    url="$(agh_open_pr "${repo}" "${BRANCH}")" || exit "$?"
    url="${url#* }" # without the draft state
    [ -n "${url}" ] || die "${BRANCH} has no open PR. Run first: just publish${id:+ ${id}}"
    about="task=${id:--} branch=${BRANCH} pr=${url}"
    info "Watching ${url} for up to ${minutes} minutes."

    while :; do
        rc=0
        json="$(agh_gh pr view "${url}" -R "${repo}" --json headRefOid,isDraft,mergeable,state,statusCheckRollup,url)" || rc=$?
        [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || exit "${rc}"
        verdict='wait'
        if [ "${rc}" -eq 0 ] && judged="$(judge_pr "$(git rev-parse HEAD)" "${required}" <<<"${json}")"; then
            verdict="$(jq -r .verdict <<<"${judged}")"
            reason="$(jq -r .reason <<<"${judged}")"
            if [ "${verdict}" = wait ] && [ "${waited}" -ge "${STARTUP_LIMIT}" ] && [ "$(jq -r .startup <<<"${judged}")" = true ]; then
                verdict=timeout
            fi
        else
            judged='{"failed":[]}'
            reason="GitHub did not give a usable answer"
        fi
        if [ "${verdict}" = wait ] && [ "${waited}" -ge "$((minutes * 60))" ]; then
            # A known failure is worth more than "timed out", even if its log is not available yet.
            verdict="$(jq -r 'if .failed != [] then "red" else "timeout" end' <<<"${judged}")"
        fi
        [ "${verdict}" = wait ] || break
        [ "${reason}" = "${last}" ] || info "Waiting: ${reason}"
        last="${reason}"
        poll_pause
        waited=$((waited + POLL_STEP))
    done

    case "${verdict}" in
        closed) die "${url} is $(jq -r .state <<<"${judged}"), so there is nothing to watch." ;;
        green)
            show_comments "${repo}" "${url}" # first: marking the PR ready can end with exit 3
            if [ "$(jq -r .draft <<<"${judged}")" = true ]; then
                if [ "${ready_on_green}" = true ]; then
                    tier="$(agh_tier)" || exit "$?"
                    if [ "${tier}" -lt 2 ]; then
                        info "CI is green on ${url}. Only marking it ready is left."
                        agh_set_host_fallback pr-status "gh pr ready ${BRANCH}"
                    fi
                    agh_gh pr ready "${url}" -R "${repo}" >&2 || exit "$?"
                else
                    info "pr.ready_on_green is false: ${url} stays a draft until the human marks it ready."
                fi
            fi
            printf '[CI:GREEN] %s\n' "${about}"
            return
            ;;
        red)
            show_failures "${repo}" "${judged}"
            show_comments "${repo}" "${url}"
            next_step "${id}"
            printf '[CI:RED] failed=%s %s\n' "$(jq -r '.failed | map(.name) | join("; ")' <<<"${judged}")" "${about}"
            ;;
        conflict)
            show_comments "${repo}" "${url}"
            next_step "${id}"
            printf '[PR:CONFLICT] %s\n' "${about}"
            ;;
        timeout)
            show_comments "${repo}" "${url}"
            printf '[CI:TIMEOUT] %s — after %s minutes: %s\n' "${about}" "$((waited / 60))" "${reason}"
            ;;
    esac
    exit "${AGH_ERROR}"
}

next_step() {
    if [ -n "$1" ]; then
        info "Next: just reopen $1 \"<reason, with the run's URL if a check failed>\""
    else
        info "Next: fix it on ${BRANCH}, commit, and run just publish again."
    fi
}

# Show why the failed checks of <judged> failed: one log per workflow run, a link for anything else.
show_failures() {
    local repo="$1" judged="$2" run name link log try rc
    while IFS=$'\t' read -r name link; do
        info "Failed: ${name} ${link}"
    done < <(jq -r '.failed[] | [.name, .url] | @tsv' <<<"${judged}")
    while IFS= read -r run; do
        info "Log of https://github.com/${repo}/actions/runs/${run}"
        log="$(mktemp "${TMPDIR:-/tmp}/pr-status-${run}.XXXXXX")"
        # Right after a run has ended its log can still be missing.
        for try in 1 2 3; do
            rc=0
            agh_gh run view "${run}" -R "${repo}" --log-failed > "${log}" </dev/null || rc=$?
            [ "${rc}" -ne 0 ] || [ ! -s "${log}" ] || break
            [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] && [ "${try}" -lt 3 ] || break
            poll_pause
        done
        if [ "${rc}" -eq 0 ] && [ -s "${log}" ]; then
            failure_excerpt "${log}" >&2
            info "Full log: ${log}"
        else
            rm -f "${log}"
            info "GitHub has no log for this run."
        fi
    done < <(jq -r '[.failed[].run | select(. != null)] | unique | .[]' <<<"${judged}")
}

# failure_excerpt <log>: per job (first column) the lines up to its last ##[error]. The plain end of a
# job's log is only the cleanup steps that ran after the failure.
failure_excerpt() {
    awk -F '\t' -v keep="${LOG_LINES}" '
        NR == FNR { total[$1]++; if (/##\[error\]/) error[$1] = total[$1]; next }
        {
            job = $1; line[job]++
            end = (job in error) ? error[job] : total[job]
            if (line[job] > end || line[job] <= end - keep) next
            if (job != shown) { print "--- " job; shown = job }
            sub(/^[^\t]*\t[^\t]*\t/, ""); sub(/^[0-9-]+T[0-9:.]+Z /, "")
            print substr($0, 1, 500)
        }' "$1" "$1"
}

# Show comments and reviews by the repository owner. Text by anyone else is untrusted input for an
# agent, so it is only counted (spec 0001 §4.10). Never changes the result of pr-status.
show_comments() {
    local repo="$1" url="$2" talk inline out
    if ! talk="$(agh_gh pr view "${url}" -R "${repo}" --json comments,reviews)" \
        || ! inline="$(agh_gh api --paginate "repos/${repo}/pulls/${url##*/}/comments")" \
        || ! out="$(jq -rn --arg owner "${repo%%/*}" --argjson talk "${talk}" --slurpfile inline <(printf '%s' "${inline}") '
            [ ($talk.comments[] | {by: .author.login, at: .createdAt, what: "comment", body}),
              ($talk.reviews[] | {by: .author.login, at: .submittedAt, what: "review \(.state)", body, state}),
              ($inline | add // [] | .[] | {by: .user.login, at: .created_at, what: "comment on \(.path):\(.line // .original_line // "?")", body}) ]
            | map(.mine = ((.by // "" | ascii_downcase) == ($owner | ascii_downcase)))
            | (map(select(.mine and (.state != "COMMENTED" or .body != ""))) | sort_by(.at) | .[]
                | "--- \($owner), \(.at), \(.what)" + (if .body == "" then "" else "\n\(.body)" end)),
              (map(select(.mine | not)) | length | select(. > 0) | "==> \(.) comment(s) or review(s) by other accounts, not shown.")
            ' 2>/dev/null)"; then
        info "WARNING: could not read the comments on ${url}."
        return 0
    fi
    [ -z "${out}" ] || printf '%s\n' "${out}" >&2
}

# --- close-superseded ------------------------------------------------------------

# task_names_pr <task file> <repo or empty> <number>: `#12`, `<repo>#12` or the PR's URL, but neither
# `#123` nor `other/repo#12`.
task_names_pr() {
    local repo="${2//./\\.}" before='(^|[^A-Za-z0-9_./-])'
    grep -qiE "${before}#$3([^0-9]|\$)" "$1" && return 0
    [ -n "${repo}" ] && grep -qiE "${before}(${repo}#|https://github\\.com/${repo}/pull/)$3([^0-9]|\$)" "$1"
}

cmd_close_superseded() {
    [ "$#" -eq 2 ] || die "usage: agent-pr.sh close-superseded <id> <pr>"
    local id="$1" pr="${2#\#}" file repo url
    [[ "${pr}" =~ ^[1-9][0-9]*$ ]] || die "'$2' is not a PR number."
    load_branch
    load_task "${id}"
    file="$(task_path)"
    repo="$(agh_origin_repo 2>/dev/null)" || repo=""
    task_names_pr "${file}" "${repo}" "${pr}" || die "${file} does not name PR #${pr}, so it is not closed."

    agh_set_host_fallback close-superseded \
        "gh pr close ${pr} --comment $(agh_sh_quote "Superseded by the PR of ${BRANCH} (task ${id}).")"
    agh_require_write # before origin is looked at: below tier 2 it often uses SSH
    repo="$(agh_origin_repo)" || exit "$?"
    url="$(agh_open_pr "${repo}" "${BRANCH}")" || exit "$?"
    url="${url#* }" # without the draft state
    [ -n "${url}" ] || die "${BRANCH} has no open PR to point at. Run first: just publish ${id}"
    [ "${url##*/}" != "${pr}" ] || die "#${pr} is the PR of task ${id} itself."
    agh_gh pr close "${pr}" -R "${repo}" --comment "Superseded by ${url} (task ${id})." >&2
    info "Closed #${pr}, superseded by ${url}."
}

main() {
    local cmd="${1:-}"
    AGC_RETRY=(agent-pr.sh "$@")
    [ "$#" -eq 0 ] || shift
    case "${cmd}" in
        publish) cmd_publish "$@" ;;
        pr-status) cmd_pr_status "$@" ;;
        close-superseded) cmd_close_superseded "$@" ;;
        *) die "usage: agent-pr.sh <publish [<id>]|pr-status [<id>] [<minutes>]|close-superseded <id> <pr>>" ;;
    esac
}

main "$@"
