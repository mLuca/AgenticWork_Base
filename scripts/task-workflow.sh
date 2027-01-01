#!/usr/bin/env bash
# Deterministic task-lifecycle helpers for the ADR-0006 Worker/Reviewer workflow.
# Called by the `just active|handoff|verdict|record-verdict|reopen|check-task-approvals` recipes and by CI.
#
#   task-workflow.sh active [base]                                    read-only view of task/* branches
#   task-workflow.sh handoff <id> <round> [note]                      Worker: gate, in-review, log, commit tasks/
#   task-workflow.sh verdict <id> <approve|changes|block> <round> <summary>
#                                                                     Reviewer: write state into $WORKER_TREE (never commits)
#   task-workflow.sh record-verdict <id> [complete]                   Worker: commit tasks/ (and set completed)
#   task-workflow.sh reopen <id> <reason>                             Worker: published task back to in-progress, or
#                                                                     blocked after round 3 (spec 0001 §4.3)
#   task-workflow.sh check-approvals <base>                           fail if a task became completed without `approved`
#
# Envelopes are the only output on stdout; progress and gate output go to stderr.
set -euo pipefail

# shellcheck source=scripts/agent-github.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-github.sh" # GitHub steps of `reopen`; defines functions only
# shellcheck source=scripts/agent-gate.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-gate.sh"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*" >&2; }

# --- frontmatter parsing (stdin = task file content) --------------------------

# The YAML frontmatter between the first two `---` lines (CRLF tolerated).
frontmatter() {
    awk '{ sub(/\r$/, "") } NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } { print }'
}

# Shared awk helpers (pass -v q="'"): YAML comments start at a `#` that opens the line or follows
# whitespace, outside quotes. Stripping them matters for the CI guard: `status: completed  # x` is
# valid YAML that taskmd reads as `completed`, so it must not read as anything else here.
# shellcheck disable=SC2016 # awk program text, not shell expansions
AWK_YAML='
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function strip_comment(s,    i, c, inq) {
        inq = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (inq != "") { if (c == inq) inq = ""; continue }
            if (c == "\"" || c == q) { inq = c; continue }
            if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t]/)) return substr(s, 1, i - 1)
        }
        return s
    }
    function unquote(s,    f) {
        s = trim(s); f = substr(s, 1, 1)
        if (length(s) >= 2 && (f == "\"" || f == q) && substr(s, length(s), 1) == f) s = substr(s, 2, length(s) - 2)
        return s
    }
    # Print each item of a flow list body (without brackets), splitting on commas outside quotes.
    function emit_flow(s,    i, c, inq, item) {
        inq = ""; item = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (inq != "") { if (c == inq) inq = "" }
            else if (c == "\"" || c == q) inq = c
            else if (c == ",") { emit(item); item = ""; continue }
            item = item c
        }
        emit(item)
    }
    function emit(s) { s = unquote(s); if (s != "") print s }
'

# Value of a top-level scalar key, comments stripped and unquoted.
fm_scalar() {
    frontmatter | awk -v key="$1" -v q="'" "${AWK_YAML}"'
        index($0, key ":") == 1 { print unquote(strip_comment(substr($0, length(key) + 2))); exit }'
}

# One tag per line; accepts an inline `tags: [a, "b"]` list or a block `- a` list (comments ignored).
fm_tags() {
    frontmatter | awk -v q="'" "${AWK_YAML}"'
        intags {
            line = trim(strip_comment($0))
            if (line == "") next                                   # blank or comment-only line
            if (substr(line, 1, 1) == "-") { emit(substr(line, 2)); next }
            intags = 0
        }
        /^tags:/ {
            rest = trim(strip_comment(substr($0, 6)))
            if (rest == "") { intags = 1; next }
            if (substr(rest, 1, 1) == "[") { rest = substr(rest, 2); sub(/\][ \t]*$/, "", rest) }
            emit_flow(rest)
        }'
}

# has_tag <tag> < file; buffered so `grep -q` exiting early never trips pipefail.
has_tag() {
    local tags
    tags="$(fm_tags)"
    grep -Fxq -- "$1" <<<"${tags}"
}

# --- helpers -------------------------------------------------------------------

# Task files (not README.md, not worklogs) under a directory.
list_task_files() {
    find "$1" -name .worklogs -prune -o -type f -name '*.md' ! -name README.md -print
}

# Path of the single task file whose frontmatter id is <id>.
task_file() {
    local dir="$1" id="$2" f
    local -a matches=()
    [ -d "${dir}" ] || die "task directory '${dir}' not found."
    while IFS= read -r f; do
        [ "$(fm_scalar id < "${f}")" = "${id}" ] && matches+=("${f}")
    done < <(list_task_files "${dir}")
    [ "${#matches[@]}" -gt 0 ] || die "no task with id '${id}' under ${dir}."
    [ "${#matches[@]}" -eq 1 ] || die "task id '${id}' is defined more than once: ${matches[*]}"
    printf '%s\n' "${matches[0]}"
}

worklog_file() { printf '%s/.worklogs/%s.md\n' "$(dirname "$1")" "$2"; }

# has_round <Worker|Reviewer> <round> <worklog>: does the worklog hold this round's entry? Only a line
# that starts like a real entry counts, so notes may mention other rounds.
has_round() {
    [ -f "$3" ] && grep -q "^$1 (Round $2/3):" "$3"
}

# Pathspecs such as `-- tasks` are relative to the current directory, so work from the repo root.
cd_repo_root() {
    local top
    top="$(git rev-parse --show-toplevel)" || die "not inside a git checkout."
    cd "${top}"
}

check_round() {
    case "$1" in
        1 | 2 | 3) ;;
        *) die "round must be 1, 2 or 3 (3-round circuit breaker), got '$1'." ;;
    esac
}

# Repository root of the current checkout; refuses main (ADR-0006 Decision 1).
task_branch_root() {
    local root branch
    root="$(git rev-parse --show-toplevel)" || die "not inside a git checkout."
    branch="$(git -C "${root}" symbolic-ref --quiet --short HEAD)" || die "detached HEAD: check out your task branch."
    case "${branch}" in
        main | master) die "refusing to commit task state on '${branch}' (ADR-0006: never commit to local main)." ;;
    esac
    printf '%s\n%s\n' "${root}" "${branch}"
}

# Uncommitted or untracked changes outside tasks/ (relative to the current repo root).
dirty_outside_tasks() {
    [ -n "$(git status --porcelain --untracked-files=all -- . ':(exclude)tasks')" ]
}

# Stage tasks/ (worklogs included) and commit only those paths.
commit_tasks() {
    git add -- tasks
    if git diff --cached --quiet -- tasks; then
        die "no task state changes to commit."
    fi
    git commit --quiet -m "$1" -- tasks
}

# Both identities `git commit` needs must resolve before anything changes task state (tpl-010):
# a commit that fails after `taskmd set` / `taskmd worklog` leaves a half-done handoff behind.
# Checking author and committer separately means a GIT_COMMITTER_*-only environment cannot pass.
require_git_identity() {
    if ! git var GIT_AUTHOR_IDENT >/dev/null 2>&1 || ! git var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
        die "no git identity: git cannot commit as this user, so nothing was changed. Set it once per project; inside the devcontainer it lives on a per-project volume and survives rebuilds (README Quick Start, ADR-0011):
       git config --file ~/.config/git/config user.name \"Your Name\"
       git config --file ~/.config/git/config user.email \"you@example.com\""
    fi
}

# --- commands ------------------------------------------------------------------

cmd_active() {
    local base="${1:-main}" branch mb f content id status tags updated found
    local -a branches files
    cd_repo_root
    git rev-parse --verify --quiet "${base}^{commit}" >/dev/null || die "base ref '${base}' not found."
    mapfile -t branches < <(git for-each-ref --format='%(refname:short)' refs/heads/task)
    if [ "${#branches[@]}" -eq 0 ]; then
        echo "No local task/* branches."
        return 0
    fi
    printf '%-48s %-12s %-26s %-16s %s\n' BRANCH TASK STATUS UPDATED TAGS
    for branch in "${branches[@]}"; do
        mb="$(git merge-base "${base}" "${branch}" || true)"
        [ -n "${mb}" ] || mb="${base}"
        updated="$(git log -1 --format=%cr "${branch}")"
        mapfile -t files < <(git diff --name-only "${mb}" "${branch}" -- tasks \
            | grep -E '\.md$' | grep -vE '(^|/)\.worklogs/|(^|/)README\.md$' || true)
        found=0
        for f in "${files[@]}"; do
            content="$(git show "${branch}:${f}" 2>/dev/null)" || continue # deleted on the branch
            id="$(fm_scalar id <<<"${content}")"
            status="$(fm_scalar status <<<"${content}")"
            tags="$(fm_tags <<<"${content}" | paste -sd, -)"
            printf '%-48s %-12s %-26s %-16s %s\n' "${branch}" "${id:-?}" "${status:-?}" "${updated}" "${tags}"
            found=1
        done
        [ "${found}" -eq 1 ] || printf '%-48s %-12s %-26s %-16s %s\n' "${branch}" "-" "(no task state committed)" "${updated}" ""
    done
}

# open_review <id> <branch>: print why the Reviewer may be in the middle of another review, or nothing if
# it isn't. Reads the working trees of all other task/* branches, because a verdict changes the file there
# before it is committed. A fix/* worktree always counts: a Fast Lane fix has no task file that would say
# whether its review is over. Never fails: what can't be read counts as an open review.
open_review() {
    local id="$1" own="$2" list line tree="" files f content status other
    list="$(git worktree list --porcelain)" || { echo "the worktrees can't be listed"; return 0; }
    while IFS= read -r line; do
        case "${line}" in
            "worktree "*) tree="${line#worktree }"; continue ;;
            "branch refs/heads/${own}") continue ;;
            "branch refs/heads/task/"*) ;;
            "branch refs/heads/fix/"*)
                echo "the Fast Lane branch ${line#branch refs/heads/} may be under review (${tree})"
                return 0
                ;;
            *) continue ;;
        esac
        files="$(list_task_files "${tree}/tasks" 2>/dev/null)" || { echo "the task files in ${tree} can't be read"; return 0; }
        while IFS= read -r f; do
            [ -n "${f}" ] || continue
            content="$(cat "${f}" 2>/dev/null)" || { echo "${f} can't be read"; return 0; }
            status="$(fm_scalar status <<<"${content}")"
            if [ -z "${status}" ]; then
                # Without frontmatter it is no task; empty or half of one is a file that is being written.
                [ -z "${content}" ] || [ "${content:0:3}" = "---" ] || continue
                echo "${f} has no status"
                return 0
            fi
            [ "${status}" = in-review ] || continue
            other="$(fm_scalar id <<<"${content}")"
            if [ "${other}" != "${id}" ] && ! has_tag approved <<<"${content}"; then
                echo "task ${other} is under review (${tree})"
                return 0
            fi
        done <<<"${files}"
    done <<<"${list}"
}

cmd_handoff() {
    [ "$#" -ge 2 ] || die "usage: handoff <id> <round> [note]"
    local id="$1" round="$2" note="${3:-}" loc root branch file status gate code wl msg sha keep rely
    check_round "${round}"
    loc="$(task_branch_root)" || exit 1 # not a process substitution: its failure must stop us
    root="${loc%%$'\n'*}"
    branch="${loc#*$'\n'}"
    cd "${root}"
    require_git_identity
    file="$(task_file tasks "${id}")"
    status="$(fm_scalar status < "${file}")"
    case "${status}" in
        in-progress | in-review) ;;
        *) die "task ${id} is '${status}'; a handoff needs in-progress (or in-review for a re-handoff)." ;;
    esac
    wl="$(worklog_file "${file}" "${id}")"
    if has_round Worker "${round}" "${wl}"; then
        die "Round ${round}/3 was already handed off for ${id}; use the next round."
    fi
    dirty_outside_tasks && die "uncommitted changes outside tasks/: commit your code before handing off."

    # The rest of tasks/ may have uncommitted changes, which the handoff commits. Then no pass is recorded.
    gate="$(agg_recipe)"
    code="$(agg_run "${gate}" "${file}" "${wl}")" || die "the gate did not pass: fix it before handing off."
    dirty_outside_tasks && die "files outside tasks/ changed while the gate ran: commit or remove them, then hand off again."

    if [ "${round}" -gt 1 ] && has_tag approved < "${file}"; then
        taskmd set "${id}" --remove-tag approved >&2 # stale approval from an earlier round
    fi
    taskmd set "${id}" --status in-review >&2
    msg="Worker (Round ${round}/3): branch=${branch}, worktree=${root}, just ${gate} passed (exit 0) at ${code}."
    [ -n "${note}" ] && msg="${msg} ${note}"
    taskmd worklog "${id}" --add "${msg} Handed off to Reviewer." >&2
    commit_tasks "chore(tasks): hand off task ${id} for review (round ${round}/3)"
    sha="$(git rev-parse HEAD)"
    info "Committed handoff ${sha}. Send the envelope below to the Reviewer (herdr agent prompt \"\$REVIEWER_PANE_ID\" ...)."
    # After the commit: of two Workers that hand off at the same time, at least one sees the other's review.
    if [ "${round}" -gt 1 ]; then
        keep="Round ${round}/3 continues the review of ${id}"
    else
        keep="$(open_review "${id}" "${branch}")"
    fi
    if [ -n "${keep}" ]; then
        info "Do not send /clear to the Reviewer: ${keep}."
    else
        info "Send /clear to the Reviewer first, wait until it is idle again, then send the envelope: no other review is open."
    fi
    # Without a push by just publish, the run of the Worker would stay the only one before the human's push.
    rely="rely on that gate run and repeat neither it nor a linter or whole test file that it covers, unless the skill names a reason"
    (agh_require_write) >/dev/null 2>&1 \
        || rely="\`just publish\` can't push here (no token, or github.tier below 2), so repeat \`just ${gate}\` in your clone"
    printf "[HANDOFF:REVIEW] task=%s branch=%s commit=%s round=%s/3 worktree=%s gate=%s passed at %s — Please activate the review-task skill: read task state via \`taskmd -d %s/tasks\`, review commit %s in your clone, %s, record the verdict with \`WORKER_TREE=%s just verdict %s <approve|changes|block> %s \"<summary>\"\`, and reply to pane %s with the envelope it prints.\n" \
        "${id}" "${branch}" "${sha}" "${round}" "${root}" "${gate}" "${code}" "${root}" "${sha}" "${rely}" "${root}" "${id}" "${round}" "${HERDR_PANE_ID:-<worker_pane_id>}"
}

cmd_verdict() {
    [ "$#" -ge 4 ] || die "usage: verdict <id> <approve|changes|block> <round> <summary>"
    local id="$1" kind="$2" round="$3" summary="$4" tree tasks file status wl branch reviewer
    check_round "${round}"
    case "${kind}" in
        approve | changes | block) ;;
        *) die "verdict must be approve, changes or block, got '${kind}'." ;;
    esac
    [ -n "${summary}" ] || die "a verdict summary is required (numbered BLOCKING items for changes/block)."
    if [ "${kind}" = changes ] && [ "${round}" -ge 3 ]; then
        die "blocking issues on Round 3/3 trip the circuit breaker: use 'block', not 'changes'."
    fi
    tree="${WORKER_TREE:-${WORKER_REPO_ROOT:-}}"
    [ -n "${tree}" ] || die "set WORKER_TREE to the worktree= path from the [HANDOFF:REVIEW] message."
    tasks="${tree}/tasks"
    file="$(task_file "${tasks}" "${id}")"
    status="$(fm_scalar status < "${file}")"
    [ "${status}" = in-review ] || die "task ${id} is '${status}' in ${tree}; expected in-review (did the Worker commit its handoff?)."
    wl="$(worklog_file "${file}" "${id}")"
    if ! has_round Worker "${round}" "${wl}"; then
        die "no 'Worker (Round ${round}/3)' handoff in ${wl}: check the round number."
    fi
    if has_round Reviewer "${round}" "${wl}"; then
        die "a Round ${round}/3 verdict is already recorded for ${id}."
    fi
    branch="$(git -C "${tree}" symbolic-ref --quiet --short HEAD 2>/dev/null || echo '?')"
    reviewer="${HERDR_PANE_ID:-<reviewer_pane_id>}"

    # State only: this command never stages or commits in the Worker's tree (ADR-0006 Decision 6).
    case "${kind}" in
        approve)
            taskmd -d "${tasks}" worklog "${id}" --add "Reviewer (Round ${round}/3): APPROVED — ${summary}" >&2
            taskmd -d "${tasks}" set "${id}" --add-tag approved >&2
            printf "[REVIEW:APPROVED] task=%s branch=%s round=%s/3 — Verdict recorded in your tree (worklog + tag approved). Run \`just record-verdict %s complete\` to commit status completed as the branch's final commit; then it is ready for human merge.\n" \
                "${id}" "${branch}" "${round}" "${id}"
            ;;
        changes)
            taskmd -d "${tasks}" worklog "${id}" --add "Reviewer (Round ${round}/3): CHANGES_REQUESTED — ${summary}" >&2
            taskmd -d "${tasks}" set "${id}" --status in-progress >&2
            printf "[REVIEW:CHANGES_REQUESTED] task=%s branch=%s round=%s/3 — Blocking items recorded in your tree's worklog for task %s (Round %s/3). Run \`just record-verdict %s\`, fix them, then \`just handoff %s %s\` and send the new envelope to pane %s.\n" \
                "${id}" "${branch}" "${round}" "${id}" "${round}" "${id}" "${id}" "$((round + 1))" "${reviewer}"
            ;;
        block)
            taskmd -d "${tasks}" worklog "${id}" --add "Reviewer (Round ${round}/3): BLOCKED — ${summary}" >&2
            taskmd -d "${tasks}" set "${id}" --status blocked >&2
            printf "[ESCALATE:BLOCKED] task=%s branch=%s round=%s/3 — Task marked blocked; the deadlock summary is in the worklog for task %s in your tree. Worker: run \`just record-verdict %s\` and stop. Human decision required.\n" \
                "${id}" "${branch}" "${round}" "${id}" "${id}"
            ;;
    esac
}

cmd_record_verdict() {
    [ "$#" -ge 1 ] || die "usage: record-verdict <id> [complete]"
    local id="$1" mode="${2:-}" loc root branch file status
    case "${mode}" in
        "" | complete) ;;
        *) die "second argument must be 'complete' or empty, got '${mode}'." ;;
    esac
    loc="$(task_branch_root)" || exit 1 # not a process substitution: its failure must stop us
    root="${loc%%$'\n'*}"
    branch="${loc#*$'\n'}"
    cd "${root}"
    require_git_identity
    file="$(task_file tasks "${id}")"
    if [ "${mode}" = complete ]; then
        has_tag approved < "${file}" || die "task ${id} has no 'approved' tag: only a [REVIEW:APPROVED] verdict allows completion."
        status="$(fm_scalar status < "${file}")"
        [ "${status}" = in-review ] || die "task ${id} is '${status}'; expected in-review + approved."
        dirty_outside_tasks && die "uncommitted changes outside tasks/ were never reviewed: commit them and hand off a new round instead."
        taskmd set "${id}" --status completed >&2
        has_tag approved < "${file}" || die "taskmd dropped the 'approved' tag while completing ${id}."
        taskmd worklog "${id}" --add "Worker: recorded [REVIEW:APPROVED]; status completed (tag approved kept) as the final commit on ${branch}, ready for human merge." >&2
        commit_tasks "chore(tasks): complete task ${id} (approved)"
        info "Task ${id} completed on ${branch}. Push the branch and open the PR; merging it marks ${id} completed on main."
    else
        commit_tasks "chore(tasks): record review verdict for task ${id}"
        info "Committed the verdict for ${id} (status: $(fm_scalar status < "${file}"))."
    fi
}

# --- reopen --------------------------------------------------------------------

# The longest matching id owns a task branch (`t-1-b` before `t-1`), as in agent-flow.sh.
require_branch_of_task() {
    local branch="$1" id="$2" f other
    [[ "${branch}" == "task/${id}-"* ]] || die "'${branch}' is not a branch of task ${id}."
    while IFS= read -r f; do
        other="$(fm_scalar id < "${f}")"
        if [ "${#other}" -gt "${#id}" ] && [[ "${branch}" == "task/${other}-"* ]]; then
            die "'${branch}' is not a branch of task ${id}, but of ${other}."
        fi
    done < <(list_task_files tasks)
}

# State of the GitHub steps of `reopen`: the commands left for the host, the repository, and the
# branch's open PR as "<isDraft> <url>" (empty without one).
LEFT=() REPO="" PR=""

# reopen_step <function> [<argument>...]: run one GitHub step. On failure print the commands in LEFT,
# unless agent-github.sh has already done that (3), and return 3 or 1.
reopen_step() {
    local rc=0
    agh_set_host_fallback reopen "${LEFT[@]}"
    "$@" || rc=$?
    [ "${rc}" -ne 0 ] || return 0
    [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || return "${rc}"
    info "The task state is committed, but the PR is not updated. Left to do:"
    printf '    %s\n' "${LEFT[@]}" >&2
    return "${AGH_ERROR}"
}

# load_open_pr <branch>: set REPO, and PR to "<isDraft> <url>" or nothing. Call it through reopen_step.
load_open_pr() {
    agh_require_write || return # before origin is looked at: below tier 2 it often uses SSH
    REPO="$(agh_origin_repo)" || return
    PR="$(agh_open_pr "${REPO}" "$1")" || return
}

# pr_to_draft <branch> [<comment>]: make the branch's open PR a draft again and comment on it.
# Returns 3 (below tier 2, no or rejected token) or 1 after printing the commands that are left for the host.
pr_to_draft() {
    local branch="$1" comment="${2:-}"
    LEFT=("gh pr ready ${branch} --undo")
    [ -z "${comment}" ] || LEFT+=("gh pr comment ${branch} --body $(agh_sh_quote "${comment}")")
    reopen_step load_open_pr "${branch}" || return
    if [ -z "${PR}" ]; then
        info "${branch} has no open PR, so there is nothing to change on GitHub."
        return 0
    fi
    if [ "${PR%% *}" != true ]; then
        reopen_step agh_gh pr ready "${PR#* }" -R "${REPO}" --undo >&2 || return
    fi
    [ -n "${comment}" ] || return 0
    LEFT=("${LEFT[@]:1}")
    reopen_step agh_gh pr comment "${PR#* }" -R "${REPO}" --body "${comment}" >&2
}

cmd_reopen() {
    [ "$#" -eq 2 ] || die "usage: reopen <id> <reason>"
    local id="$1" reason="$2" loc root branch file status wl round comment rc=0
    # One line that no other recipe can read as a round entry ("Worker (Round 2/3)").
    reason="$(tr -s '[:space:]' ' ' <<<"${reason}" | sed 's/^ //; s/ $//; s/(Round /(round /g')"
    [ -n "${reason}" ] || die "a reason is required, for example the URL of the failed run."
    loc="$(task_branch_root)" || exit 1 # not a process substitution: its failure must stop us
    root="${loc%%$'\n'*}"
    branch="${loc#*$'\n'}"
    cd "${root}"
    require_git_identity
    file="$(task_file tasks "${id}")"
    require_branch_of_task "${branch}" "${id}"
    status="$(fm_scalar status < "${file}")"
    [ "${status}" = completed ] || die "task ${id} is '${status}'; only a completed (published) task can be reopened."
    wl="$(worklog_file "${file}" "${id}")"
    round="$({ grep -oE '^Worker \(Round [1-3]/3\):' "${wl}" 2>/dev/null || true; } | grep -oE '[1-3]/' | sort | tail -n 1)" || round=""
    round="${round%/}"
    [ -n "${round}" ] || die "no handoff of ${id} in ${wl}, so there is no round to continue from."
    # A commit limited to tasks/ is impossible during a merge, and it would pick up edits made by hand.
    if [ -n "$(git status --porcelain --untracked-files=all -- tasks)" ] || git rev-parse --verify --quiet MERGE_HEAD >/dev/null; then
        die "tasks/ has uncommitted changes or a merge is in progress: finish that first."
    fi
    agh_tier >/dev/null || exit "${AGH_ERROR}" # an invalid config must not stop it halfway
    agg_forget || exit 1 # the pass that CI or the human just contradicted

    if [ "${round}" -lt 3 ]; then
        taskmd set "${id}" --status in-progress --remove-tag approved >&2
        taskmd worklog "${id}" --add "Worker: reopened after Round ${round}/3: ${reason}" >&2
        commit_tasks "chore(tasks): reopen task ${id} after round ${round}/3"
        pr_to_draft "${branch}" || rc=$?
        info "Fix it test-first, commit, then: just handoff ${id} $((round + 1))"
        printf '[TASK:REOPENED] task=%s next_round=%s\n' "${id}" "$((round + 1))"
        exit "${rc}"
    fi

    # No round 4 (circuit breaker). The commit is pushed so that the PR no longer says "completed".
    taskmd set "${id}" --status blocked --remove-tag approved >&2
    taskmd worklog "${id}" --add "Worker: blocked, reopened after Round 3/3: ${reason}" >&2
    commit_tasks "chore(tasks): block task ${id} after round 3/3"
    comment="Task ${id} is blocked after review round 3/3: ${reason}"
    LEFT=("git push origin ${branch}" "gh pr ready ${branch} --undo" "gh pr comment ${branch} --body $(agh_sh_quote "${comment}")")
    agh_set_host_fallback reopen "${LEFT[@]}"
    { agh_verify_main_rules && agh_push origin "${branch}"; } || rc=$?
    if [ "${rc}" -eq 0 ]; then
        pr_to_draft "${branch}" "${comment}" || rc=$?
    elif [ "${rc}" -ne "${AGH_NEEDS_HOST}" ]; then
        (agh_tier0 reopen "the push failed, the commit is kept" "${LEFT[@]}") || rc=$?
    fi
    printf '[ESCALATE:BLOCKED] task=%s branch=%s round=3/3 — Task marked blocked; the reason is in its worklog. Worker: stop. Human decision required.\n' \
        "${id}" "${branch}"
    exit "${rc}"
}

cmd_check_approvals() {
    [ "$#" -ge 1 ] || die "usage: check-approvals <base-ref>"
    local base="$1" mb kind src f new old status checked=0 bad=0
    cd_repo_root
    git rev-parse --verify --quiet "${base}^{commit}" >/dev/null \
        || die "base ref '${base}' not found (fetch it first, e.g. git fetch origin main)."
    mb="$(git merge-base "${base}" HEAD)" || die "no merge base between '${base}' and HEAD."
    # -z --name-status -M: a rename (R<score>) carries its source path, so the "before" version of a
    # renamed task is read from where it lived on the base instead of looking new.
    while IFS= read -r -d '' kind; do
        IFS= read -r -d '' src
        case "${kind}" in
            R*) IFS= read -r -d '' f ;;
            *) f="${src}" ;;
        esac
        [[ "${f}" == *.md && ! "${f}" =~ (^|/)\.worklogs/ && ! "${f}" =~ (^|/)README\.md$ ]] || continue
        new="$(git show "HEAD:${f}")"
        status="$(fm_scalar status <<<"${new}")"
        [ "${status}" = completed ] || continue
        old="$(git show "${mb}:${src}" 2>/dev/null || true)"
        [ "$(fm_scalar status <<<"${old}")" = completed ] && continue # completed before this change
        checked=$((checked + 1))
        if has_tag approved <<<"${new}"; then
            echo "ok: ${f} is completed with tag 'approved'."
        elif [ -n "${old}" ] && has_tag human <<<"${old}"; then
            echo "ok: ${f} is a human-gate task (tag 'human' predates this change)."
        else
            echo "ERROR: ${f} sets status: completed without the 'approved' tag (ADR-0006 Decision 4)." >&2
            bad=1
        fi
    done < <(git diff -z --name-status -M --diff-filter=AMR "${mb}" HEAD -- tasks)
    echo "Checked ${checked} newly completed task(s) since ${mb:0:12}."
    return "${bad}"
}

main() {
    [ "$#" -ge 1 ] || die "usage: task-workflow.sh <active|handoff|verdict|record-verdict|reopen|check-approvals> ..."
    local cmd="$1"
    AGC_RETRY=(task-workflow.sh "$@")
    shift
    case "${cmd}" in
        active) cmd_active "$@" ;;
        handoff) cmd_handoff "$@" ;;
        verdict) cmd_verdict "$@" ;;
        record-verdict) cmd_record_verdict "$@" ;;
        reopen) cmd_reopen "$@" ;;
        check-approvals) cmd_check_approvals "$@" ;;
        *) die "unknown command '${cmd}'." ;;
    esac
}

main "$@"
