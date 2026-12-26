#!/usr/bin/env bash
# Pull-request helpers for the agent recipes (spec 0001 §4.3; ADR-0012 Decisions 1, 2, 4 and 8).
# Called by `just publish` and `just close-superseded` in the worktree of the branch they are about.
#
#   agent-pr.sh publish [<id>]              verify, run the gate, push the branch, open or refresh its draft PR
#   agent-pr.sh close-superseded <id> <pr>  close a PR that the task file names, pointing at the task's PR
#
# Neither writes or commits task state. The [PR:OPENED] envelope is the only output on stdout.
# Exit codes are the shared ones of agent-github.sh: 0 success, 1 error, 3 needs host.
set -euo pipefail

# shellcheck source=scripts/agent-github.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-github.sh"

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

# Files whose change can weaken the checks that run on the PR, or that steer the agents (spec 0001 §4.7).
GATE_PATHS=(justfile template.just scripts tests .github .githooks .agents .claude/settings.json)

# link <repo or empty> <commit> <text> <path>: a Markdown link that outlives the branch.
link() {
    if [ -n "$1" ]; then
        printf '[%s](https://github.com/%s/blob/%s/%s)' "$3" "$1" "$2" "${4// /%20}"
    else
        # shellcheck disable=SC2016 # Markdown backticks
        printf '%s (`%s`)' "$3" "$4"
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
    # Three dots: what this branch changed since it left main. Without rename detection, a moved gate
    # file is listed under its old path as well.
    gates="$(git -c core.quotePath=false diff --name-only --no-renames origin/main...HEAD -- "${GATE_PATHS[@]}")" \
        || die "could not compare ${BRANCH} with origin/main."
    printf '\n## Gate changes\n\n'
    if [ -n "${gates}" ]; then
        printf 'These files decide what the checks on this PR verify, or steer the agents. Review them closely:\n\n'
        while IFS= read -r file; do
            # shellcheck disable=SC2016 # Markdown backticks
            printf -- '- `%s`\n' "${file}"
        done <<<"${gates}"
    else
        printf 'none\n'
    fi
}

# --- GitHub ----------------------------------------------------------------------

# Quote for a POSIX shell, readable: these commands are pasted by a human.
sh_quote() {
    local escaped="'\\''"
    printf "'%s'" "${1//\'/"${escaped}"}"
}

# Print the URL of the branch's open PR into main; empty when there is none. `--head` matches the bare
# branch name, so a fork's PR from a branch with the same name has to be left out.
open_pr_url() {
    local json
    json="$(agh_gh pr list -R "$1" --head "${BRANCH}" --base main --state open --json url,isCrossRepository)" || return
    jq -r '[.[] | select(.isCrossRepository == false) | .url][0] // ""' <<<"${json}" 2>/dev/null || die "unexpected answer from gh pr list."
}

# --- publish ---------------------------------------------------------------------

cmd_publish() {
    [ "$#" -le 1 ] || die "usage: agent-pr.sh publish [<id>]"
    local id="${1:-}" title body changes repo gate url rc=0
    load_branch
    if [ -n "${id}" ]; then
        load_task "${id}"
    elif [[ "${BRANCH}" == task/* ]]; then
        die "a task branch needs its task id, usage: just publish <id>"
    fi
    if [[ "${BRANCH}" == task/* ]] && [ "$(task_get '.status == "completed" and any(.tags[]?; . == "approved")')" != true ]; then
        die "task ${id} is not completed with the approved tag. After [REVIEW:APPROVED], run: just record-verdict ${id} complete"
    fi
    changes="$(git -c core.quotePath=false status --porcelain --untracked-files=all)"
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
        "gh pr create --draft --base main --head ${BRANCH} --title $(sh_quote "${title}") --body $(sh_quote "${body}")"
    agh_verify_main_rules # token, HTTPS origin and branch rules, in this order

    gate=check
    [ ! -f .agentic-template ] || gate=check-template
    info "Running the verification gate: just ${gate}"
    just "${gate}" >&2 || die "just ${gate} failed: nothing was pushed."

    agh_push -u origin "${BRANCH}"
    url="$(create_or_refresh_pr "${repo}" "${title}" "${body}")" || rc=$?
    if [ "${rc}" -ne 0 ]; then
        info "${BRANCH} is already pushed; only its PR is missing or outdated. Run just publish again to finish."
        exit "${rc}"
    fi
    printf '[PR:OPENED] task=%s branch=%s pr=%s\n' "${id:--}" "${BRANCH}" "${url}"
}

# Print the URL of the branch's open PR, after giving it <body>, or of a new draft PR.
create_or_refresh_pr() {
    local repo="$1" title="$2" body="$3" url
    url="$(open_pr_url "${repo}")" || return
    if [ -n "${url}" ]; then
        info "Reusing ${url} and refreshing its body."
        agh_gh pr edit "${url}" -R "${repo}" --body "${body}" >&2 || return
    else
        url="$(agh_gh pr create -R "${repo}" --draft --base main --head "${BRANCH}" --title "${title}" --body "${body}")" || return
        url="$(grep -oE 'https://[^[:space:]]+/pull/[0-9]+' <<<"${url}" | tail -n 1)" || die "gh pr create printed no PR URL."
    fi
    printf '%s\n' "${url}"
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
    local id="$1" pr="${2#\#}" file repo url host_command rc=0
    [[ "${pr}" =~ ^[1-9][0-9]*$ ]] || die "'$2' is not a PR number."
    load_branch
    load_task "${id}"
    file="$(task_path)"
    repo="$(agh_origin_repo 2>/dev/null)" || repo=""
    task_names_pr "${file}" "${repo}" "${pr}" || die "${file} does not name PR #${pr}, so it is not closed."

    host_command="gh pr close ${pr} --comment $(sh_quote "Superseded by the PR of ${BRANCH} (task ${id}).")"
    agh_set_host_fallback close-superseded "${host_command}"
    agh_load_token || rc=$?
    [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || agh_tier0 close-superseded "no GH_TOKEN in the main checkout's .env (Tier 0), see .env.example" "${host_command}"
    [ "${rc}" -eq 0 ] || exit "${rc}"
    repo="$(agh_origin_repo)" || exit "$?"
    url="$(open_pr_url "${repo}")" || exit "$?"
    [ -n "${url}" ] || die "${BRANCH} has no open PR to point at. Run first: just publish ${id}"
    [ "${url##*/}" != "${pr}" ] || die "#${pr} is the PR of task ${id} itself."
    agh_gh pr close "${pr}" -R "${repo}" --comment "Superseded by ${url} (task ${id})." >&2
    info "Closed #${pr}, superseded by ${url}."
}

main() {
    local cmd="${1:-}"
    [ "$#" -eq 0 ] || shift
    case "${cmd}" in
        publish) cmd_publish "$@" ;;
        close-superseded) cmd_close_superseded "$@" ;;
        *) die "usage: agent-pr.sh <publish [<id>]|close-superseded <id> <pr>>" ;;
    esac
}

main "$@"
