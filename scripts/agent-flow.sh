#!/usr/bin/env bash
# Task pick-up and cleanup helpers for the agent recipes (spec 0001 §4.3; ADR-0012 Decisions 5 to 7).
# Called by `just sync-main`, `just start-task`, `just pick` and `just cleanup-merged`; works from any
# worktree of the repository.
#
#   agent-flow.sh sync-main               fetch origin and fast-forward local main (never commits)
#   agent-flow.sh start-task [--offline] <id> [base]
#                                         sync main, then create or reuse .worktrees/task-<id>
#   agent-flow.sh pick [--offline]        sync main, then print the id of the next task an agent may take;
#                                         if the sync brought new scripts, those go on, once
#   agent-flow.sh cleanup-merged          remove the branches of merged PRs with their worktrees
#
# The worktree path, task id or cleanup summary is the only output on stdout; progress, reasons and git
# output go to stderr.
# Exit codes are the shared ones of agent-github.sh: 0 success, 1 error, 2 nothing to pick, 3 needs host.
set -euo pipefail

# shellcheck source=scripts/agent-github.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-github.sh"
# shellcheck source=scripts/agent-config.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-config.sh"

die() { printf 'ERROR: %s\n' "$*" >&2; exit "${AGH_ERROR}"; }
info() { printf '==> %s\n' "$*" >&2; }
idle() { info "$*"; exit "${AGH_IDLE}"; }

# Set by restart_pick for the script it starts, and for nothing that one starts.
RESTARTED="${AGENT_FLOW_RESTARTED:-}"
unset AGENT_FLOW_RESTARTED

# --- worktrees and branches ------------------------------------------------------

ref_exists() { git show-ref --verify --quiet "$1"; }

# Path of the worktree that has <branch> checked out; empty when there is none.
worktree_of() {
    local field path="" found=""
    while IFS= read -r -d '' field; do
        case "${field}" in
            "worktree "*) path="${field#worktree }" ;;
            "branch refs/heads/$1") found="${path}" ;;
        esac
    done < <(git worktree list --porcelain -z)
    [ -z "${found}" ] || printf '%s\n' "${found}"
}

# A worktree can be registered under a path that is gone or that exists only on the host.
require_worktree_dir() {
    [ -d "$2" ] || die "'$1' is checked out in ${2}, which does not exist here. If that worktree is gone, run: git worktree prune"
}

# --- sync-main -------------------------------------------------------------------

cmd_sync_main() {
    [ "$#" -eq 0 ] || die "usage: agent-flow.sh sync-main"
    local root wt changes ahead target old=""
    root="$(agh_main_root)"
    cd "${root}"
    agh_set_host_fallback "sync main" "git switch main" "git pull --ff-only"
    agh_fetch --prune origin
    ref_exists refs/remotes/origin/main || die "origin has no 'main' branch."
    # Read once: what is checked below is exactly what the ref update uses.
    target="$(git rev-parse refs/remotes/origin/main)"

    wt="$(worktree_of main)"
    if [ -n "${wt}" ]; then
        require_worktree_dir main "${wt}"
        changes="$(git -C "${wt}" -c core.quotePath=false status --porcelain --untracked-files=no)"
        [ -z "${changes}" ] || die "main is checked out in ${wt}, which has uncommitted changes to tracked files:
${changes}
Commit them on a branch, stash or discard them, then try again."
    fi

    if ref_exists refs/heads/main; then
        old="$(git rev-parse refs/heads/main)"
        ahead="$(git rev-list --count "${target}..${old}")"
        [ "${ahead}" -eq 0 ] || die "local main has ${ahead} commit(s) that origin/main does not (diverged, or committed locally). Nobody commits to main (ADR-0006): move them to a branch, then reset main."
        if [ "${old}" = "${target}" ]; then
            info "main is up to date ($(git rev-parse --short refs/heads/main))."
            return 0
        fi
    fi

    if [ -n "${wt}" ]; then
        git -C "${wt}" merge --ff-only refs/remotes/origin/main >&2 || die "could not fast-forward main in ${wt}."
    else
        # A fast-forward, as checked above. Git refuses if main is no longer at <old> (empty: must not exist).
        git update-ref -m "sync-main: fast-forward to origin/main" refs/heads/main "${target}" "${old}" \
            || die "could not update main. If it changed in the meantime, try again."
    fi
    info "main is now at $(git log -1 --format='%h %s' refs/heads/main)."
}

# In place of sync-main for --offline: change to the main worktree root and use main as it is.
use_main_offline() {
    local root
    root="$(agh_main_root)"
    cd "${root}"
    ref_exists refs/heads/main || die "there is no local 'main' branch. Run on the host, in the main checkout: git switch main"
    info "WARNING: --offline skips sync-main, so main may be stale ($(git log -1 --format='%h %s' refs/heads/main)). Keeping it fresh is the human's job: run git pull --ff-only on the host."
}

# --- start-task ------------------------------------------------------------------

TASKS_TMP=""
trap '[ -z "${TASKS_TMP}" ] || rm -rf "${TASKS_TMP}"' EXIT

# Set TASK_TITLE from the task file on main. main may be checked out nowhere, so taskmd reads an export.
TASK_TITLE=""
load_task_title() {
    local json=""
    TASKS_TMP="$(mktemp -d)"
    git archive refs/heads/main tasks | tar -x -C "${TASKS_TMP}" || die "could not read tasks/ from main."
    # taskmd also matches titles and file names, so compare the id it found.
    json="$(taskmd -d "${TASKS_TMP}/tasks" --worktree-scope isolated get "$1" --exact --format json 2>/dev/null)" || json=""
    TASK_TITLE="$(jq -r --arg id "$1" 'select(.id == $id) | .title' <<<"${json}")"
    [ -n "${TASK_TITLE}" ] || die "no task with id '$1' on main."
}

# slugify <title>: lowercase words joined by '-', at most 50 characters, cut between words.
slugify() {
    local slug
    slug="$(LC_ALL=C tr '[:upper:]' '[:lower:]' <<<"$1" | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
    if [ "${#slug}" -gt 50 ]; then
        slug="${slug:0:51}"
        slug="${slug%-*}"
        slug="${slug:0:50}"
    fi
    printf '%s\n' "${slug:-work}"
}

# Name of the task's existing branch, local or else on origin, whatever its slug: titles change, and
# branches made by hand have their own slugs. Empty when there is none. Call it after load_task_title.
find_task_branch() {
    local prefix ref other longer
    local -a found=()
    # task/t-1-b-slug belongs to task t-1-b when there is one, not to t-1 (the same rule as in pick).
    longer="$(taskmd -d "${TASKS_TMP}/tasks" --worktree-scope isolated list --format json \
        | jq -r --arg id "$1" '.[].id | select(startswith($id + "-"))')" || die "taskmd could not read the tasks of main."
    for prefix in refs/heads/ refs/remotes/origin/; do
        while IFS= read -r ref; do
            [ -n "${ref}" ] || continue
            while IFS= read -r other; do
                [ -z "${other}" ] || [[ "${ref}" != "${prefix}task/${other}-"* ]] || continue 2
            done <<<"${longer}"
            found+=("${ref#"${prefix}"}")
        done < <(git for-each-ref --format='%(refname)' "${prefix}task/$1-*")
        [ "${#found[@]}" -eq 0 ] || break
    done
    [ "${#found[@]}" -le 1 ] || die "task $1 has more than one branch: ${found[*]}. Delete or rename the wrong ones."
    [ "${#found[@]}" -eq 0 ] || printf '%s\n' "${found[0]}"
}

# Same tolerance as link_workspace_skills in base-image/agent-container-init.sh: warn, never fail.
link_skills() {
    local tree="$1" id="$2" target="../.agents/skills" link="$1/.claude/skills" err
    [ -d "${tree}/.agents/skills" ] || return 0
    if [ -L "${link}" ] && [ "$(readlink "${link}")" = "${target}" ]; then return 0; fi
    if err="$({ mkdir -p "${tree}/.claude" && ln -sfnT "${target}" "${link}"; } 2>&1)"; then return 0; fi
    cat >&2 <<WARN

############################################################################################
WARNING: could not create the workspace link .claude/skills -> ../.agents/skills
  in ${tree}
  Why:    the filesystem refused it (${err:-unknown error}). On a Windows host this usually
          means Developer Mode is off.
  Impact: Claude Code in this worktree will NOT load the repo skills in .agents/skills.
  Fix:    on Windows, turn on Developer Mode (Settings > System > For developers), or keep
          the clone in the WSL2 filesystem. Then rerun: just start-task ${id}
############################################################################################

WARN
}

cmd_start_task() {
    local offline=0
    if [ "${1:-}" = --offline ]; then
        offline=1
        shift
    fi
    [ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -n "$1" ] || die "usage: agent-flow.sh start-task [--offline] <id> [<base>]"
    local id="$1" base="${2:-}" path branch wt start
    # The id becomes part of a path, a branch name and a ref pattern.
    [[ "${id}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "'${id}' is not a task id."
    # Both change to the main worktree root.
    if [ "${offline}" -eq 1 ]; then use_main_offline; else cmd_sync_main; fi
    load_task_title "${id}"
    path="${PWD}/.worktrees/task-${id}"
    branch="$(find_task_branch "${id}")"

    if [ -n "${branch}" ]; then
        [ -z "${base}" ] || info "${branch} already exists, ignoring base '${base}'."
        wt="$(worktree_of "${branch}")"
        if [ -n "${wt}" ]; then
            require_worktree_dir "${branch}" "${wt}"
            [ "${wt}" -ef "${path}" ] || die "'${branch}' is already checked out in ${wt}, not in ${path}."
            info "Reusing the worktree of ${branch}."
            link_skills "${path}" "${id}"
            printf '%s\n' "${path}"
            return 0
        fi
    fi
    [ ! -e "${path}" ] || die "${path} already exists, but not as a worktree of this task's branch. Check it, then move or remove it."

    if [ -z "${branch}" ]; then
        # A commit id, not a branch name, so the new branch does not track its base.
        start="$(git rev-parse --verify --quiet --end-of-options "${base:-refs/heads/main}^{commit}")" \
            || die "base '${base}' not found. Branches on GitHub need the origin/ prefix."
        branch="task/${id}-$(slugify "${TASK_TITLE}")"
        info "Creating ${branch} from ${base:-main}."
        git worktree add -b "${branch}" "${path}" "${start}" >&2 || die "could not create the worktree."
    elif ref_exists "refs/heads/${branch}"; then
        info "Attaching a worktree to the existing ${branch}."
        git worktree add "${path}" "${branch}" >&2 || die "could not attach a worktree to ${branch}."
    else
        info "Continuing ${branch} from origin."
        git worktree add --track -b "${branch}" "${path}" "origin/${branch}" >&2 || die "could not attach a worktree to ${branch}."
    fi
    link_skills "${path}" "${id}"
    printf '%s\n' "${path}"
}

# without_github <reason>: why a recipe goes on without GitHub, for messages: the declared tier 0, else <reason>.
without_github() {
    if [ "$(agh_tier)" = 0 ]; then agh_no_token_reason; else printf '%s\n' "$1"; fi
}

# --- pick ------------------------------------------------------------------------

# Set AGENT_PRS to the head branches of the open agent PRs: task/* from this repository, never from a
# fork (ADR-0012 Decision 9). Without a usable token pick works from the branches alone (spec 0001 §4.6).
# load_agent_prs <offline> <limit>
AGENT_PRS=()
load_agent_prs() {
    local offline="$1" limit="$2" repo json="" heads rc=0
    agh_set_host_fallback "count open PRs" "gh pr list"
    agh_load_token || rc=$?
    if [ "${rc}" -eq 0 ]; then
        { repo="$(agh_origin_repo)" \
            && json="$(agh_gh pr list -R "${repo}" --state open --limit 1000 --json headRefName,isCrossRepository)"; } || rc=$?
    fi
    if [ "${rc}" -eq 0 ]; then
        heads="$(jq -r '.[] | select(.isCrossRepository | not) | .headRefName | select(startswith("task/"))' <<<"${json}" 2>/dev/null)" \
            || die "unexpected answer from gh pr list."
        [ -z "${heads}" ] || mapfile -t AGENT_PRS <<<"${heads}"
    elif [ "${rc}" -eq "${AGH_NEEDS_HOST}" ] || [ "${offline}" -eq 1 ]; then
        info "$(without_github "No usable GH_TOKEN or no connection"): open PRs could not be counted. Going by local and remote-tracking branches only."
    else
        die "could not list the open PRs, so the limit of ${limit} cannot be checked."
    fi
}

# Print a new directory with <ref>'s tasks/ and its task list as list.json. The .taskmd.yaml comes
# along because it can change the order of `taskmd next`.
export_tasks() {
    local dir
    # Called in $(...), where bash switches errexit off, so every step needs its own check.
    dir="$(mktemp -d "${TASKS_TMP}/XXXXXX")" || die "could not create a temporary directory."
    mkdir "${dir}/tasks" || die "could not create ${dir}/tasks."
    if git cat-file -e "$1:tasks" 2>/dev/null; then
        git archive "$1" tasks | tar -x -C "${dir}" || die "could not read tasks/ from $1."
    fi
    if git cat-file -e "$1:.taskmd.yaml" 2>/dev/null; then
        git show "$1:.taskmd.yaml" > "${dir}/.taskmd.yaml" || die "could not read .taskmd.yaml from $1."
    fi
    (cd "${dir}" && taskmd -d tasks --worktree-scope isolated list --format json > list.json) \
        || die "taskmd could not read the tasks of $1."
    printf '%s\n' "${dir}"
}

# One line per in-flight branch: its name, a tab, and the ref to read its task file from.
in_flight_branches() {
    local head ref sha
    git for-each-ref --format='%(refname:lstrip=2)%09%(refname)' refs/heads/task/
    while read -r sha head ref; do
        # A pushed branch counts once, unless its local and remote versions differ.
        [ "$(git rev-parse --verify --quiet "refs/heads/${head}")" = "${sha}" ] || printf '%s\t%s\n' "${head}" "${ref}"
    done < <(git for-each-ref --format='%(objectname) %(refname:lstrip=3) %(refname)' refs/remotes/origin/task/)
    for head in "${AGENT_PRS[@]}"; do
        # A PR whose branch was not fetched: main has the only version of the task file.
        ref_exists "refs/heads/${head}" || ref_exists "refs/remotes/origin/${head}" || printf '%s\trefs/heads/main\n' "${head}"
    done
}

# Print {branch, id, touches} for every in-flight branch, given the task list of main. The branch of a
# task that is completed on main was merged and only awaits cleanup, so its touches are left out.
in_flight_tasks() {
    local main_list="$1" branches branch ref dir entry
    branches="$(in_flight_branches)"
    while IFS=$'\t' read -r branch ref; do
        [ -n "${branch}" ] || continue
        dir="$(export_tasks "${ref}")"
        # The longest matching id, so that task/t-1-b-slug belongs to t-1-b rather than t-1.
        entry="$(jq -nc --arg branch "${branch}" --slurpfile own "${dir}/list.json" --slurpfile main "${main_list}" '
            ($own[0] + $main[0] | map(.id | select(. as $id | $branch | startswith("task/\($id)-"))) | max_by(length)) as $id
            | ([$own[0][], $main[0][] | select(.id == $id)][0]) as $task # the version on the branch, if any
            | any($main[0][]; .id == $id and .status == "completed") as $done
            | {branch: $branch, id: $id, touches: (if $done then [] else $task.touches // [] end)}')"
        [ "$(jq -r '.id' <<<"${entry}")" != null ] || info "WARNING: no task found for ${branch}, so overlaps with it cannot be checked."
        printf '%s\n' "${entry}"
    done <<<"${branches}"
}

# restart_pick <scripts before the sync>: if the sync changed the scripts on main, go on with those of the
# main checkout, because this one may not know the settings that came with them. Only once: the new script
# syncs again and could find yet another change. It does nothing if the main checkout has another branch;
# the loaded reader then refuses settings that it doesn't know. Call it in the main worktree root.
restart_pick() {
    [ -z "${RESTARTED}" ] && [ "$(scripts_on_main)" != "$1" ] || return 0
    [ "$(git symbolic-ref --quiet HEAD)" = refs/heads/main ] && [ -f scripts/agent-flow.sh ] || return 0
    info "New scripts on main: starting pick again with them."
    AGENT_FLOW_RESTARTED=1 exec bash scripts/agent-flow.sh pick # no arguments: --offline syncs nothing
}
scripts_on_main() { git rev-parse --verify --quiet refs/heads/main:scripts || true; }

cmd_pick() {
    local offline=0 scripts max_open template=false dir verdicts verdict id detail humans=""
    if [ "${1:-}" = --offline ]; then
        offline=1
        shift
    fi
    [ "$#" -eq 0 ] || die "usage: agent-flow.sh pick [--offline]"
    # Both change to the main worktree root.
    if [ "${offline}" -eq 1 ]; then
        use_main_offline
    else
        scripts="$(scripts_on_main)"
        cmd_sync_main
        restart_pick "${scripts}"
    fi
    # Read only now, so a limit that was just merged counts.
    max_open="$(agc_get pr.max_open)" || exit "$?"
    load_agent_prs "${offline}" "${max_open}"
    [ "${#AGENT_PRS[@]}" -lt "${max_open}" ] || idle "${#AGENT_PRS[@]} agent PRs open; waiting for a merge"

    TASKS_TMP="$(mktemp -d)"
    dir="$(export_tasks refs/heads/main)"
    # taskmd leaves out blocked tasks and knows the order, but not tags and touches. Its default limit is 5.
    (cd "${dir}" && taskmd -d tasks --worktree-scope isolated next --status pending --limit 1000000 --format json > next.json) \
        || die "taskmd could not order the tasks of main."
    in_flight_tasks "${dir}/list.json" > "${dir}/in-flight.json"
    if git cat-file -e refs/heads/main:.agentic-template 2>/dev/null; then template=true; fi

    # One line per candidate, in order: verdict, id, detail.
    verdicts="$(jq -nr --argjson template "${template}" --slurpfile next "${dir}/next.json" \
        --slurpfile list "${dir}/list.json" --slurpfile flight "${dir}/in-flight.json" '
        def norm: sub("^(\\./)+"; "") | sub("/+$"; "") | if . == "." then "" else . end; # "" is the whole repository
        def within($dir): $dir == "" or . == $dir or startswith($dir + "/");
        def overlaps($other): norm as $a | ($other | norm) as $b | ($a | within($b)) or ($b | within($a));
        INDEX($list[0][]; .id) as $tasks
        | $next[0][] | .id as $id
        | ($tasks[$id].tags // []) as $tags | ($tasks[$id].touches // []) as $touches
        | [$flight[] | select(.id == $id) | .branch] as $own
        | [$flight[] | .branch as $branch | .touches[] as $theirs | $touches[] | select(overlaps($theirs))
            | "\(.) overlaps \($theirs) of \($branch)"] as $overlaps
        | if $template and (any($tags[]; . == "template-maintenance") | not) then empty
          elif any($tags[]; . == "human") then ["human", $id, "it needs the human"]
          elif $own != [] then ["skip", $id, "already in flight on \($own[0])"]
          elif $overlaps != [] then ["skip", $id, $overlaps[0]]
          else ["ok", $id, ""] end
        | @tsv')"

    while IFS=$'\t' read -r verdict id detail; do
        case "${verdict}" in
            ok)
                printf '%s\n' "${id}"
                return 0
                ;;
            human) humans="${humans:+${humans}, }${id}" ;;
        esac
        [ -z "${id}" ] || info "Skipping ${id}: ${detail}."
    done <<<"${verdicts}"
    [ -z "${humans}" ] || idle "next step needs the human: ${humans}"
    idle "no eligible task"
}

# --- cleanup-merged --------------------------------------------------------------

REMOVED=() KEPT=() SKIPPED=() # lines of the summary
REMOTE=()                     # "<branch> <sha>" of removed branches that may still exist on origin

# judge_with_github <repo> <branch> <sha>: print "<verdict><tab><reason>" from the PRs of the branch.
# Forks are left out, because `--head` matches the bare branch name.
judge_with_github() {
    local json
    json="$(agh_gh pr list -R "$1" --head "$2" --state all --limit 100 --json number,state,headRefOid,baseRefName,isCrossRepository)" || return
    jq -r --arg sha "$3" '
        map(select(.isCrossRepository == false)) | sort_by(-.number)
        | map(select(.state == "MERGED")) as $merged
        | map(select(.state == "OPEN"))[0] as $open
        | ($merged | map(select(.baseRefName == "main"))) as $landed
        | ($landed | map(select(.headRefOid == $sha))[0]) as $done
        | if $open then ["kept", "PR #\($open.number) is open"]
          elif $done then ["remove", "PR #\($done.number)"]
          elif $landed != [] then ["skipped",
            "WARNING: its tip \($sha[:7]) is not the head \($landed[0].headRefOid[:7]) of merged PR #\($landed[0].number); it may hold other work"]
          elif $merged != [] then ["kept", "PR #\($merged[0].number) was merged into \($merged[0].baseRefName), not main"]
          elif . != [] then ["kept", "PR #\(.[0].number) was closed without a merge"]
          else ["kept", "it has no PR"] end
        | @tsv' <<<"${json}" 2>/dev/null || die "unexpected answer from gh pr list."
}

# The same without a token (spec 0001 §4.6), from origin/main as last fetched.
judge_by_ancestry() {
    if ! git merge-base --is-ancestor "$2" refs/remotes/origin/main; then
        printf 'kept\tnot contained in origin/main as last fetched; if its PR was squash-merged, delete it yourself\n'
    # A merged tip is the second parent of a merge. One on the main line itself is a branch just started.
    elif grep -qx "$2" <<<"$(git rev-list --first-parent refs/remotes/origin/main)"; then
        printf 'kept\tit has no commits of its own yet\n'
    else
        printf 'remove\tcontained in origin/main\n'
    fi
}

# remove_local <branch> <sha> <why> <caller's directory>: remove the worktree and the branch, never by force.
remove_local() {
    local branch="$1" sha="$2" wt err
    wt="$(worktree_of "${branch}")"
    if [ -n "${wt}" ]; then
        if [ "${wt}" -ef "${PWD}" ]; then
            KEPT+=("${branch} it is checked out in the main checkout; run git switch main there first")
            return
        elif [ ! -d "${wt}" ]; then
            KEPT+=("${branch} its locked worktree ${wt} does not exist here")
            return
        elif [[ "$4/" == "$(cd "${wt}" && pwd -P)"/* ]]; then
            KEPT+=("${branch} its worktree contains your current directory; run this again from ${PWD}")
            return
        elif [ -n "$(git -C "${wt}" status --porcelain --untracked-files=all)" ]; then
            KEPT+=("${branch} ${wt} has uncommitted changes")
            return
        elif ! err="$(LC_ALL=C git worktree remove "${wt}" 2>&1)"; then
            KEPT+=("${branch} git did not remove its worktree: $(paste -sd' ' <<<"${err}")")
            return
        fi
    fi
    # It could have moved since it was judged.
    if [ "$(git rev-parse --verify --quiet "refs/heads/${branch}")" != "${sha}" ]; then
        SKIPPED+=("${branch} WARNING: it changed during the cleanup")
    elif ! err="$(LC_ALL=C git branch -D "${branch}" 2>&1)"; then
        KEPT+=("${branch} git did not delete it: $(paste -sd' ' <<<"${err}")")
    else
        REMOVED+=("${branch} $3${wt:+, with ${wt}}")
        REMOTE+=("${branch} ${sha}")
    fi
}

# Delete the branches in REMOTE on origin where they still are at the same commit. Returns 1 or 3 when
# something is left to do, after printing the commands for it.
remove_remote() {
    local repo="$1" entry branch sha json now rc=0 failed=0
    local -a todo=() left=()
    for entry in "${REMOTE[@]}"; do
        read -r branch sha <<<"${entry}"
        # Unlike git/ref/..., this answers [] when there is no such branch. It matches prefixes.
        if json="$(agh_gh api "repos/${repo}/git/matching-refs/heads/${branch}")" \
            && now="$(jq -r --arg ref "refs/heads/${branch}" '.[] | select(.ref == $ref) | .object.sha' <<<"${json}" 2>/dev/null)"; then
            if [ "${now}" = "${sha}" ]; then
                todo+=("${branch}")
            elif [ -n "${now}" ]; then
                info "WARNING: ${branch} is kept on origin, because it is now at ${now:0:7}, not at the merged ${sha:0:7}."
            fi
        else
            info "WARNING: could not check whether ${branch} still exists on origin."
            failed=1
        fi
    done
    [ "${#todo[@]}" -gt 0 ] || return "${failed}"

    left=("${todo[@]/#/git push origin --delete }")
    agh_set_host_fallback cleanup-merged "${left[@]}"
    agh_verify_main_rules || return
    for branch in "${todo[@]}"; do
        rc=0
        agh_push --delete origin "${branch}" || rc=$?
        [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || return "${rc}"
        left=("${left[@]:1}")
        agh_set_host_fallback cleanup-merged "${left[@]}"
        if [ "${rc}" -ne 0 ]; then
            info "Left to do: git push origin --delete ${branch}"
            failed=1
        fi
    done
    return "${failed}"
}

# Update the Reviewer's clone (scripts/herdr-start.sh) and delete its branches that are gone here.
prune_review_clone() {
    local clone="${REVIEW_CLONE:-/tmp/herdr-review/$(basename "${PWD}")}" origin branch track err
    if [ ! -d "${clone}/.git" ]; then
        info "No Reviewer clone at ${clone}."
        return 0
    fi
    origin="$(git -C "${clone}" remote get-url origin 2>/dev/null)" || origin=""
    # The clone's origin is a path on this machine, possibly of a linked worktree.
    if [ ! -d "${origin}" ] || [ "$(cd "${origin}" && agh_main_root)" != "$(pwd -P)" ]; then
        info "WARNING: ${clone} is not a clone of ${PWD}, so it is left alone."
        return 0
    fi
    git -C "${clone}" fetch --prune --quiet origin >&2 || {
        info "WARNING: could not update the Reviewer clone ${clone}."
        return "${AGH_ERROR}"
    }
    while read -r branch track; do
        [ "${track}" = "[gone]" ] || continue
        if err="$(git -C "${clone}" branch -D "${branch}" 2>&1)"; then
            info "Deleted ${branch} in the Reviewer clone."
        else
            info "WARNING: ${branch} stays in the Reviewer clone ${clone}: ${err}"
        fi
    done < <(git -C "${clone}" for-each-ref --format='%(refname:lstrip=2) %(upstream:track)' refs/heads)
}

# summary <word> [<branch> <text>]...
summary() {
    local word="$1" line
    shift
    for line in "$@"; do printf '%-9s%s — %s\n' "${word}:" "${line%% *}" "${line#* }"; done
}

cmd_cleanup_merged() {
    [ "$#" -eq 0 ] || die "usage: agent-flow.sh cleanup-merged"
    # On the host the worktrees' container paths do not exist, and `git worktree prune` would drop them all.
    [ "${AGENTIC_WORK_CONTAINER:-}" = 1 ] || die "run this inside the devcontainer: worktrees are registered with paths that exist only there."
    local caller root repo="" sha branch verdict why judged rc=0
    local -a branches=() verdicts=() host=()
    # `just` changes the directory, so its recipe passes the one it was called from.
    caller="$(cd "${AGENT_CALLER_DIR:-${PWD}}" && pwd -P)"
    root="$(agh_main_root)"
    cd "${root}"

    agh_set_host_fallback "ask GitHub for merged PRs" "gh pr list --state merged"
    agh_load_token || rc=$?
    if [ "${rc}" -eq 0 ]; then repo="$(agh_origin_repo)"; elif [ "${rc}" -ne "${AGH_NEEDS_HOST}" ]; then exit "${rc}"; fi

    # Judge every branch before removing any, so that an API failure leaves everything as it was.
    mapfile -t branches < <(git for-each-ref --format='%(objectname) %(refname:lstrip=2)' refs/heads/task/ refs/heads/plan/ refs/heads/fix/)
    if [ "${rc}" -eq 0 ]; then
        for judged in "${branches[@]}"; do
            read -r sha branch <<<"${judged}"
            why="$(judge_with_github "${repo}" "${branch}" "${sha}")" || rc=$?
            [ "${rc}" -eq 0 ] || break
            verdicts+=("${why}")
        done
        [ "${rc}" -eq 0 ] || [ "${rc}" -eq "${AGH_NEEDS_HOST}" ] || die "could not get the PRs of ${branch}, so nothing was removed."
    fi
    if [ "${rc}" -ne 0 ]; then
        repo=""
        verdicts=()
        ref_exists refs/remotes/origin/main || die "origin/main is not known here. Run: just sync-main"
        info "$(without_github "No usable GH_TOKEN"): only branches contained in origin/main ($(git log -1 --format='%h, %cr' refs/remotes/origin/main)) are removed."
        for judged in "${branches[@]}"; do
            read -r sha branch <<<"${judged}"
            verdicts+=("$(judge_by_ancestry "${branch}" "${sha}")")
        done
    fi

    git worktree prune --verbose >&2 # first: a branch counts as checked out in a worktree that is gone
    for judged in "${!branches[@]}"; do
        read -r sha branch <<<"${branches[judged]}"
        IFS=$'\t' read -r verdict why <<<"${verdicts[judged]}"
        case "${verdict}" in
            remove) remove_local "${branch}" "${sha}" "${why}" "${caller}" ;;
            skipped) SKIPPED+=("${branch} ${why}") ;;
            *) KEPT+=("${branch} ${why}") ;;
        esac
    done

    rc=0
    if [ -n "${repo}" ]; then
        remove_remote "${repo}" || rc=$?
    else
        for judged in "${REMOTE[@]}"; do
            read -r branch sha <<<"${judged}"
            [ "$(git rev-parse --verify --quiet "refs/remotes/origin/${branch}")" != "${sha}" ] || host+=("git push origin --delete ${branch}")
        done
        [ "${#host[@]}" -eq 0 ] || (agh_tier0 cleanup-merged "branches that may still exist on GitHub" "${host[@]}") || rc=$?
    fi
    prune_review_clone || [ "${rc}" -ne 0 ] || rc="${AGH_ERROR}"

    summary removed "${REMOVED[@]}"
    summary kept "${KEPT[@]}"
    summary skipped "${SKIPPED[@]}"
    [ "${#branches[@]}" -gt 0 ] || info "No task/*, plan/* or fix/* branches."
    return "${rc}"
}

main() {
    local cmd="${1:-}"
    AGC_RETRY=(agent-flow.sh "$@")
    [ "$#" -eq 0 ] || shift
    case "${cmd}" in
        sync-main) cmd_sync_main "$@" ;;
        start-task) cmd_start_task "$@" ;;
        pick) cmd_pick "$@" ;;
        cleanup-merged) cmd_cleanup_merged "$@" ;;
        *) die "usage: agent-flow.sh <sync-main|start-task [--offline] <id> [<base>]|pick [--offline]|cleanup-merged>" ;;
    esac
}

# sync-main can replace this very file; on one line, bash has read all it needs before that happens.
main "$@"; exit "$?"
