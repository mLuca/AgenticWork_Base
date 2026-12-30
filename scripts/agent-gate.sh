#!/usr/bin/env bash
# The verification gate as `just handoff` and `just publish` run it, and the record of the commit it
# passed on, which saves `just publish` from repeating it (spec 0001 §4.3). Source it from a script that
# runs in the root of a checkout:
#
#   . "$(dirname "${BASH_SOURCE[0]}")/agent-gate.sh"
#   commit="$(agg_run <recipe> [<own file>...])"       # run the gate, record a pass, print the commit
#   commit="$(agg_passed <recipe> [<own file>...])"    # may HEAD rely on the recorded pass?
#   agg_forget                                         # delete the record
#   agg_changes [<own file>...]                        # uncommitted changes in all other files
#
# <own file>s are the files whose content the gate need not have seen: a task's own file and its worklog.
#
# The record is one line, "<recipe> <full commit SHA>", in the git directory of the worktree. It exists
# only after a pass, and every gate run deletes it first. It saves time and proves nothing: CI is the
# independent run. In every unclear case agg_passed says no, because one gate run too many costs a minute.

_agg_info() { printf '==> %s\n' "$*" >&2; }
_agg_error() { printf 'ERROR: %s\n' "$*" >&2; return 1; }

_agg_record() { git rev-parse --git-path agenticwork-gate-passed; }

# AgenticWork_Base gates on check-template; derived projects (marker removed by init-project) on check.
agg_recipe() { if [ -f .agentic-template ]; then echo check-template; else echo check; fi; }

agg_forget() {
    local record
    if ! record="$(_agg_record)" || ! rm -f -- "${record}"; then
        _agg_error "could not delete the record of the last gate run."
    fi
}

# Uncommitted and untracked changes in all files but the given ones.
agg_changes() {
    local file
    local -a paths=(.)
    for file in "$@"; do paths+=(":(exclude,literal)${file}"); done
    git status --porcelain --untracked-files=all --ignore-submodules=none -- "${paths[@]}"
}

# The commit and the branch that are checked out.
_agg_head() {
    git rev-parse --verify 'HEAD^{commit}' || return
    git symbolic-ref --quiet HEAD || true
}

# agg_run <recipe> [<own file>...]: run the gate and print the commit it passed on. Fails if the gate fails
# or HEAD moves meanwhile. The pass is recorded only if nothing but <own file>s differed from that commit,
# before and after the run; the caller decides whether other changes are an error.
agg_run() {
    local recipe="$1" head before after record
    shift
    agg_forget || return 1
    head="$(_agg_head)" && before="$(agg_changes "$@")" || return 1
    _agg_info "Running the verification gate: just ${recipe}"
    just "${recipe}" >&2 || { _agg_error "just ${recipe} failed."; return 1; }
    [ "$(_agg_head)" = "${head}" ] || { _agg_error "HEAD moved while the gate ran, so its result belongs to no commit."; return 1; }
    after="$(agg_changes "$@")" || return 1
    head="${head%%$'\n'*}"
    if [ -z "${before}${after}" ]; then
        # Renamed into place, so that it is never half written.
        { record="$(_agg_record)" && printf '%s %s\n' "${recipe}" "${head}" > "${record}.new" && mv -f -- "${record}.new" "${record}"; } \
            || _agg_info "Could not record the pass, so just publish will run the gate again."
    else
        _agg_info "Not recording the pass, so just publish will run the gate again. Uncommitted during the run:"
        printf '%s\n' "${before:-${after}}" >&2
    fi
    printf '%s\n' "${head}"
}

# agg_passed <recipe> [<own file>...]: print the recorded commit if HEAD can rely on its pass: it is HEAD, or
# an ancestor without a merge in between from which HEAD differs only in <own file>s. Otherwise say why not
# and fail. It runs as a condition, where `set -e` is off, so every step handles its own failure.
agg_passed() {
    local recipe="$1" record commit head merges changed file own
    shift
    record="$(_agg_record)" && [ -f "${record}" ] || { _agg_info "No pass of the gate is recorded here."; return 1; }
    # The whole file must be exactly the line that agg_run writes for this gate.
    { read -r _ commit < "${record}" && [[ "${commit}" =~ ^[0-9a-f]{40,64}$ ]] \
        && printf '%s %s\n' "${recipe}" "${commit}" | cmp -s - "${record}" && [ "$(git cat-file -t "${commit}")" = commit ]; } 2>/dev/null \
        || { _agg_info "The record of the last gate run is unusable, or names another gate than ${recipe}."; return 1; }
    head="$(git rev-parse --verify 'HEAD^{commit}')" || return 1
    if [ "${commit}" != "${head}" ]; then
        git merge-base --is-ancestor "${commit}" "${head}" || { _agg_info "The gate passed at ${commit}, which HEAD does not contain."; return 1; }
        merges="$(git rev-list --count --min-parents=2 "${commit}..${head}")" || return 1
        [ "${merges}" = 0 ] || { _agg_info "The gate passed at ${commit}, but there was a merge since."; return 1; }
        # Git quotes names with special characters, which then equal no own file.
        changed="$(git -c core.quotePath=false diff-tree -r --name-only --no-renames --ignore-submodules=none "${commit}" "${head}")" || return 1
        [ "$#" -gt 0 ] || { _agg_info "The gate passed at ${commit}, but not at HEAD."; return 1; }
        while IFS= read -r file; do
            [ -n "${file}" ] || continue
            for own in "$@"; do [ "${file}" != "${own}" ] || continue 2; done
            _agg_info "The gate passed at ${commit}, but ${file} changed since."
            return 1
        done <<<"${changed}"
    fi
    printf '%s\n' "${commit}"
}
