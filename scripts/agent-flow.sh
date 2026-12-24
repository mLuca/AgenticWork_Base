#!/usr/bin/env bash
# Task pick-up helpers for the agent recipes (spec 0001 §4.3; ADR-0012 Decisions 5 and 7).
# Called by `just sync-main` and `just start-task`; works from any worktree of the repository.
#
#   agent-flow.sh sync-main               fetch origin and fast-forward local main (never commits)
#   agent-flow.sh start-task <id> [base]  sync main, then create or reuse .worktrees/task-<id>
#
# The worktree path is the only output on stdout; progress and git output go to stderr.
# Exit codes are the shared ones of agent-github.sh: 0 success, 1 error, 3 needs host.
set -euo pipefail

# shellcheck source=scripts/agent-github.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-github.sh"

die() { printf 'ERROR: %s\n' "$*" >&2; exit "${AGH_ERROR}"; }
info() { printf '==> %s\n' "$*" >&2; }

# --- fetch -----------------------------------------------------------------------

AUTH_ERRORS='Authentication failed|Invalid username or token|could not read (Username|Password)'

# run_fetch [<git -c options>...] -- <fetch arguments>: fetch without prompting. Git's output goes to
# stderr; returns 1 on failure, or 3 when origin wants a (different) credential.
run_fetch() {
    local -
    set +x
    local out rc=0
    local -a opts=()
    while [ "$1" != -- ]; do opts+=("$1"); shift; done
    shift
    out="$(GIT_TERMINAL_PROMPT=0 GIT_ASKPASS='' LC_ALL=C git "${opts[@]}" fetch "$@" 2>&1)" || rc=$?
    [ "${rc}" -ne 0 ] || { [ -z "${out}" ] || printf '%s\n' "${out}" >&2; return 0; }
    if grep -qE "${AUTH_ERRORS}" <<<"${out}"; then return "${AGH_NEEDS_HOST}"; fi
    printf '%s\n' "${out}" >&2
    return "${AGH_ERROR}"
}

# fetch_origin <fetch arguments>: a public origin needs no token, so .env is read only after origin
# asked for a credential. The token then reaches just this git process, as in agh_push.
fetch_origin() {
    local -
    set +x
    local rc=0
    run_fetch -- "$@" || rc=$?
    [ "${rc}" -ne 0 ] || return 0
    [ "${rc}" -eq "${AGH_NEEDS_HOST}" ] || die "could not fetch from origin."

    rc=0
    agh_load_token || rc=$?
    [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || needs_host_pull "origin is private and there is no GH_TOKEN in the main checkout's .env (Tier 0), see .env.example"
    [ "${rc}" -eq 0 ] || exit "${rc}"
    agh_origin_repo >/dev/null || exit "$?"
    GH_TOKEN="${_AGH_TOKEN}" run_fetch -c credential.helper= -c 'credential.helper=!gh auth git-credential' -- "$@" || rc=$?
    [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || needs_host_pull "token invalid or expired, see .env.example"
    [ "${rc}" -eq 0 ] || die "could not fetch from origin."
}

needs_host_pull() { agh_tier0 "sync main" "$1" "git switch main" "git pull --ff-only"; }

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
    local root wt changes ahead
    root="$(agh_main_root)"
    cd "${root}"
    fetch_origin --prune origin
    ref_exists refs/remotes/origin/main || die "origin has no 'main' branch."

    wt="$(worktree_of main)"
    if [ -n "${wt}" ]; then
        require_worktree_dir main "${wt}"
        changes="$(git -C "${wt}" -c core.quotePath=false status --porcelain --untracked-files=no)"
        [ -z "${changes}" ] || die "main is checked out in ${wt}, which has uncommitted changes to tracked files:
${changes}
Commit them on a branch, stash or discard them, then try again."
    fi

    if ref_exists refs/heads/main; then
        ahead="$(git rev-list --count refs/remotes/origin/main..refs/heads/main)"
        [ "${ahead}" -eq 0 ] || die "local main has ${ahead} commit(s) that origin/main does not (diverged, or committed locally). Nobody commits to main (ADR-0006): move them to a branch, then reset main."
        if [ "$(git rev-parse refs/heads/main)" = "$(git rev-parse refs/remotes/origin/main)" ]; then
            info "main is up to date ($(git rev-parse --short refs/heads/main))."
            return 0
        fi
    fi

    if [ -n "${wt}" ]; then
        git -C "${wt}" merge --ff-only refs/remotes/origin/main >&2 || die "could not fast-forward main in ${wt}."
    else
        # Fast-forward only, because the refspec has no leading '+'.
        fetch_origin origin refs/heads/main:refs/heads/main
    fi
    info "main is now at $(git log -1 --format='%h %s' refs/heads/main)."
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
# branches made by hand have their own slugs. Empty when there is none.
find_task_branch() {
    local prefix
    local -a found=()
    for prefix in refs/heads/ refs/remotes/origin/; do
        mapfile -t found < <(git for-each-ref --format='%(refname)' "${prefix}task/$1-*")
        [ "${#found[@]}" -eq 0 ] || break
    done
    [ "${#found[@]}" -le 1 ] || die "task $1 has more than one branch: ${found[*]#"${prefix}"}. Delete or rename the wrong ones."
    [ "${#found[@]}" -eq 0 ] || printf '%s\n' "${found[0]#"${prefix}"}"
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
    [ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -n "$1" ] || die "usage: agent-flow.sh start-task <id> [<base>]"
    local id="$1" base="${2:-}" path branch wt start
    # The id becomes part of a path, a branch name and a ref pattern.
    [[ "${id}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "'${id}' is not a task id."
    cmd_sync_main # also changes to the main worktree root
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

main() {
    local cmd="${1:-}"
    [ "$#" -eq 0 ] || shift
    case "${cmd}" in
        sync-main) cmd_sync_main "$@" ;;
        start-task) cmd_start_task "$@" ;;
        *) die "usage: agent-flow.sh <sync-main|start-task <id> [<base>]>" ;;
    esac
}

# sync-main can replace this very file; on one line, bash has read all it needs before that happens.
main "$@"; exit "$?"
