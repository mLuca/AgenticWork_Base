#!/usr/bin/env bash
# Shared GitHub helpers for the agent recipes (spec 0001 §4.1, §4.2, §4.6; ADR-0012 Decisions 1-2;
# github.tier and github.merge_gate: spec 0003 §4.3 and §4.4, ADR-0014 Decision 3).
# Source it from a script that runs under `set -euo pipefail`. It defines functions, and stops exporting
# a GH_TOKEN or GITHUB_TOKEN from the environment, so that no other process inherits one:
#
#   . "$(dirname "${BASH_SOURCE[0]}")/agent-github.sh"
#   agh_set_host_fallback publish "git push -u origin ${branch}" "gh pr create --draft ..."
#   agh_fetch --prune origin                  # tokenless unless origin asks for a credential
#   agh_verify_main_rules                     # before every push
#   agh_push -u origin "${branch}"
#   url="$(agh_gh pr view --json url --jq .url)"
#
# Contract of every function:
#   * Failures are returned as AGH_ERROR or AGH_NEEDS_HOST, so an unhandled one ends a `set -e` caller
#     with the exit code the recipes share. Only agh_tier0 exits by itself.
#   * Results go to stdout; messages, host commands and git's output go to stderr.
#   * The token stays in a non-exported variable and reaches only the `gh` and `git` processes started
#     here. Functions that touch it switch xtrace off, so `bash -x` does not print it.
#   * The declared github.tier is a ceiling: at 0 no token is loaded, at 1 every write returns 3 with the
#     host commands. An invalid config on main is AGH_ERROR. Only agh_fetch, which syncs main, can get past
#     settings that need newer scripts (agc_sync_tier).

export -n GH_TOKEN GITHUB_TOKEN # first: sourcing the reader already starts a git process

# shellcheck source=scripts/agent-config.sh
. "$(dirname "${BASH_SOURCE[0]}")/agent-config.sh"

# Exit codes shared by all agent recipes (spec 0001 §4.3).
# shellcheck disable=SC2034 # used by the scripts that source this file
{
    AGH_OK=0         # success
    AGH_ERROR=1      # error
    AGH_IDLE=2       # nothing to do, or waiting on the human
    AGH_NEEDS_HOST=3 # the human has to run the printed commands on the host
}

# CI job (ci.yml) that must be a required check on main before agents may push.
AGH_APPROVAL_CHECK="Completed tasks carry the approved tag"

_AGH_TOKEN=""
_AGH_FALLBACK_ACTION="this step"
_AGH_FALLBACK_COMMANDS=()

_agh_error() {
    printf 'ERROR: %s\n' "$*" >&2
    return "${AGH_ERROR}"
}

# --- Tier 0 fallback ------------------------------------------------------------

# agh_tier0 <action> <reason> [<host command>...]: print what the human has to run, then exit 3.
# Call it in a subshell to print the commands and carry on.
agh_tier0() {
    local action="$1" reason="$2"
    shift 2
    {
        printf '==> Needs host (%s): %s\n' "${action}" "${reason}"
        if [ "$#" -gt 0 ]; then
            printf 'Run on the host, in the main checkout of this repository:\n'
            printf '    %s\n' "$@"
        fi
    } >&2
    exit "${AGH_NEEDS_HOST}"
}

# agh_set_host_fallback <action> [<host command>...]: the commands every helper below prints when it
# has to give up with exit 3 (no token, 401, unverified rules, workflow-file push). Set it first.
agh_set_host_fallback() {
    _AGH_FALLBACK_ACTION="$1"
    shift
    _AGH_FALLBACK_COMMANDS=("$@")
}

# Print the registered fallback with <reason> and return 3.
_agh_needs_host() {
    (agh_tier0 "${_AGH_FALLBACK_ACTION}" "$1" "${_AGH_FALLBACK_COMMANDS[@]}") || return "$?"
}

_agh_token_rejected() { _agh_needs_host "token invalid or expired, see .env.example"; }

# --- declared tier ----------------------------------------------------------------

# Print github.tier of main as last synced. Not cached: a sync can change it while a recipe runs.
agh_tier() { agc_get github.tier; }

# agh_no_token_reason [<tier>]: why there is no token to use, for messages.
agh_no_token_reason() {
    local tier="${1:-}"
    [ -n "${tier}" ] || tier="$(agh_tier)" || return "${AGH_ERROR}"
    if [ "${tier}" = 0 ]; then
        printf 'the project declares tier 0 (github.tier in %s on main), so no token is used\n' "${AGC_FILE}"
    else
        printf "no GH_TOKEN in the main checkout's .env (Tier 0), see .env.example\n"
    fi
}

# --- repository and token -------------------------------------------------------

# Absolute path of the main worktree, from any directory of any linked worktree.
agh_main_root() {
    local common
    common="$(git rev-parse --git-common-dir 2>/dev/null)" || {
        _agh_error "not inside a git checkout."
        return
    }
    # Relative (`.git`, `../.git`) inside the main checkout; CDPATH must not reinterpret it.
    (CDPATH='' cd -- "${common}" && cd .. && pwd)
}

# agh_load_token [<tier>]
# Load the token from the main worktree's .env (never sourced), else from GH_TOKEN in the environment.
# Returns 3 without a message when there is none, or when the project declares tier 0, so callers can
# choose a mode that needs no token. Only agh_fetch passes the tier.
agh_load_token() {
    local -
    set +x
    local root tier="${1:-}" value=""
    _AGH_TOKEN=""
    root="$(agh_main_root)" || return
    [ -n "${tier}" ] || tier="$(agh_tier)" || return "${AGH_ERROR}"
    [ "${tier}" != 0 ] || return "${AGH_NEEDS_HOST}"
    if [ -f "${root}/.env" ]; then
        value="$({ grep -aE '^[[:space:]]*GH_TOKEN=' "${root}/.env" || true; } | tail -n 1 | cut -d= -f2-)"
        value="${value%$'\r'}"
        case "${value}" in
            \"*\" | \'*\')
                value="${value#?}"
                value="${value%?}"
                ;;
        esac
    fi
    _AGH_TOKEN="${value:-${GH_TOKEN:-}}"
    export -n _AGH_TOKEN # not even when the caller runs with allexport
    [ -n "${_AGH_TOKEN}" ] || return "${AGH_NEEDS_HOST}"
}

_agh_require_token() {
    local -
    set +x
    local rc=0 reason
    [ -z "${_AGH_TOKEN}" ] || return 0
    agh_load_token || rc=$?
    [ "${rc}" -eq "${AGH_NEEDS_HOST}" ] || return "${rc}"
    reason="$(agh_no_token_reason)" || return
    _agh_needs_host "${reason}"
}

# agh_require_write: for anything that changes GitHub. Returns 3 with the fallback below tier 2 or without
# a token, before anything else is looked at: such projects often have an SSH origin or no rulesets.
agh_require_write() {
    local tier
    tier="$(agh_tier)" || return "${AGH_ERROR}"
    case "${tier}" in
        0) _agh_needs_host "$(agh_no_token_reason)" ;; # also when a token was loaded before main changed
        1) _agh_needs_host "the project declares tier 1 (github.tier in ${AGC_FILE} on main), so recipes only read from GitHub" ;;
        *) _agh_require_token ;;
    esac
}

# Print captured output on stderr, with the token masked when one is loaded.
_agh_show_masked() {
    local -
    set +x
    local out="$1"
    [ -z "${_AGH_TOKEN}" ] || out="${out//"${_AGH_TOKEN}"/***}"
    [ -z "${out}" ] || printf '%s\n' "${out}" >&2
}

# --- gh -------------------------------------------------------------------------

# _agh_only_reads <gh arguments>: whether the call is on the short list of reading calls. gh has many ways
# to spell a write (-XPOST, -fa=b, --input, graphql), so anything unknown counts as one.
_agh_only_reads() {
    local path=""
    case "${1:-} ${2:-}" in
        "pr list" | "pr view" | "run view") return 0 ;;
        "api "*) shift ;;
        *) return 1 ;;
    esac
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --paginate) ;;
            --jq)
                [ "$#" -ge 2 ] || return 1
                shift
                ;;
            repos/*)
                [ -z "${path}" ] || return 1
                path="$1"
                ;;
            *) return 1 ;;
        esac
        shift
    done
    [ -n "${path}" ]
}

# agh_gh <gh arguments>: run gh with the token for this one call. A 401 returns 3 with the fallback, and so
# does a write below tier 2; every other failure returns 1, so gh's own exit codes never read as "idle" or
# "needs host".
agh_gh() {
    local -
    set +x
    local err rc=0
    if _agh_only_reads "$@"; then
        _agh_require_token || return
    else
        agh_require_write || return
    fi
    # stdout streams through; only stderr is captured.
    { err="$(GH_TOKEN="${_AGH_TOKEN}" gh "$@" 2>&1 >&3 3>&-)" || rc=$?; } 3>&1
    _agh_show_masked "${err}"
    [ "${rc}" -ne 0 ] || return 0
    if grep -qE 'HTTP 401|Bad credentials' <<<"${err}"; then
        _agh_token_rejected
        return
    fi
    return "${AGH_ERROR}"
}

# --- helpers for PR recipes -----------------------------------------------------

# agh_sh_quote <value>: quote for a POSIX shell, readable: these commands are pasted by a human.
agh_sh_quote() {
    local escaped="'\\''"
    printf "'%s'" "${1//\'/"${escaped}"}"
}

# agh_open_pr <owner/repo> <branch>: print "<isDraft> <url>" of the branch's open PR into main; nothing
# when there is none. `--head` matches the bare branch name, so a fork's PR from a branch with the same
# name has to be left out.
agh_open_pr() {
    local json
    json="$(agh_gh pr list -R "$1" --head "$2" --base main --state open --json url,isDraft,isCrossRepository)" || return
    jq -r '[.[] | select(.isCrossRepository == false)][0] // empty | "\(.isDraft) \(.url)"' \
        <<<"${json}" 2>/dev/null || _agh_error "unexpected answer from gh pr list."
}

# --- origin ---------------------------------------------------------------------

# Print <owner>/<repo> of origin. Only plain HTTPS GitHub URLs pass: the credential helper does not
# apply to SSH, and pushes must go to the repository whose rules were checked.
agh_origin_repo() {
    local url push repo
    url="$(git remote get-url origin 2>/dev/null)" || {
        _agh_error "no 'origin' remote."
        return
    }
    if [[ "${url}" =~ ^(ssh://)?[^/@]+@github\.com(:[0-9]+/|[:/])(.+)$ ]]; then
        repo="${BASH_REMATCH[3]%.git}"
        _agh_error "origin uses SSH, but the token only works over HTTPS. Switch it with:
    git remote set-url origin https://github.com/${repo}.git"
        return
    fi
    if [[ "${url}" =~ ^https://github\.com/([A-Za-z0-9-]+/[A-Za-z0-9._-]+)$ ]]; then
        repo="${BASH_REMATCH[1]%.git}"
    fi
    if [ -z "${repo:-}" ] || [ "${repo%/}" != "${repo}" ]; then
        # Any user:password@ part stays out of the message.
        _agh_error "origin must be https://github.com/<owner>/<repo>(.git), got '$(sed -E 's#//[^/@]*@#//***@#' <<<"${url}")'."
        return
    fi
    push="$(git remote get-url --push --all origin)" || return "${AGH_ERROR}"
    if [ "${push}" != "${url}" ]; then
        _agh_error "origin has a different push URL (remote.origin.pushurl or url.*.pushInsteadOf). Remove it, so pushes go to ${url}."
        return
    fi
    printf '%s\n' "${repo}"
}

# --- branch rules of main -------------------------------------------------------

# All active rules of main as one JSON array. The endpoint omits bypass actors (ADR-0012 Decision 1).
_agh_main_rules() {
    local json
    json="$(agh_gh api --paginate "repos/$1/rules/branches/main")" || return
    jq -cs 'if all(.[]; type == "array") then add // [] else error("unexpected answer") end' \
        <<<"${json}" 2>/dev/null || _agh_error "unexpected answer from the branch rules API."
}

# Verify that main is protected as spec 0001 §4.2 requires. Anything else, including an API failure,
# is "not verified": it prints the reason and the fallback and returns 3. agh_push does not call this.
# Only a push needs it, so below tier 2 it returns 3 without looking at main.
# With github.merge_gate `approval` on main, one pull_request rule must also require an approval that a later
# push dismisses and that covers the last push (spec 0002 §4.4). Rules spread over several don't add up to
# that. The endpoint shows neither bypass actors nor tag rulesets; setup-github.sh checks those.
agh_verify_main_rules() {
    local repo gate rules missing rc=0
    agh_require_write || return
    gate="$(agc_get github.merge_gate)" || return "${AGH_ERROR}"
    repo="$(agh_origin_repo)" || return
    rules="$(_agh_main_rules "${repo}")" || rc=$?
    [ "${rc}" -ne "${AGH_NEEDS_HOST}" ] || return "${rc}" # already explained by agh_gh
    if [ "${rc}" -ne 0 ] || ! missing="$(jq -r --arg check "${AGH_APPROVAL_CHECK}" --arg gate "${gate}" '
            (["pull_request", "non_fast_forward", "deletion"] - map(.type) | .[] | "rule \(.)"),
            (map(select(.type == "required_status_checks") | .parameters.required_status_checks[].context)
                | if index([$check]) then empty else "required check \"\($check)\"" end),
            (if $gate == "approval" and (any(.[] | select(.type == "pull_request") | .parameters;
                    (.required_approving_review_count | type == "number" and . >= 1)
                    and .dismiss_stale_reviews_on_push == true and .require_last_push_approval == true) | not)
                then "one pull_request rule with 1 or more approvals and both dismiss_stale_reviews_on_push and require_last_push_approval (github.merge_gate is approval; the human applies it with: just setup-github)"
                else empty end)
        ' <<<"${rules}" 2>/dev/null)"; then
        _agh_needs_host "protection of main not verified: could not read its branch rules"
        return
    fi
    [ -z "${missing}" ] || _agh_needs_host "protection of main not verified, missing: $(paste -sd, - <<<"${missing}" | sed 's/,/, /g')"
}

# _agh_plan_has_no_rulesets <owner/repo>: whether GitHub refuses the branch rules only because a private
# repository's plan has none. Same rule as plan_has_no_rulesets in setup-github.sh: a token without the
# permission, or a rate limit, answers 403 as well.
_agh_plan_has_no_rulesets() {
    local private err
    private="$(agh_gh api "repos/$1" --jq .private 2>/dev/null)" && [ "${private}" = true ] || return 1
    err="$(agh_gh api "repos/$1/rules/branches/main" 2>&1 >/dev/null)" && return 1
    case "${err}" in
        *"not accessible"* | *"rate limit"*) return 1 ;;
        *"HTTP 403"*) return 0 ;;
    esac
    return 1
}

# Print the names of main's required checks, one per line. None is an error: a caller waiting for
# "all required checks" must not take an empty list for green. At tier 1 a plan without rulesets returns 3
# with the fallback; at tier 2 it can't publish anyway, so there it is an error.
agh_required_checks() {
    local repo rules names tier rc=0
    _agh_require_token || return
    repo="$(agh_origin_repo)" || return
    rules="$(_agh_main_rules "${repo}")" || rc=$?
    if [ "${rc}" -ne 0 ]; then
        [ "${rc}" -eq "${AGH_ERROR}" ] || return "${rc}"
        tier="$(agh_tier)" || return "${AGH_ERROR}"
        [ "${tier}" = 1 ] && _agh_plan_has_no_rulesets "${repo}" || return "${rc}"
        _agh_needs_host "this private repository's plan has no rulesets, so the required checks are unknown"
        return
    fi
    names="$(jq -r 'map(select(.type == "required_status_checks") | .parameters.required_status_checks[].context)
        | unique | .[]' <<<"${rules}" 2>/dev/null)" || names=""
    [ -n "${names}" ] || {
        _agh_error "no required checks found in the branch rules of main."
        return
    }
    printf '%s\n' "${names}"
}

# --- git over the network -------------------------------------------------------

# What git prints when origin wants a (different) credential.
_AGH_GIT_AUTH_ERRORS='Authentication failed|Invalid username or token|could not read (Username|Password)'

# _agh_git <git arguments>: run git without prompts or configured credential helpers (the empty helper
# clears them), so only what the caller adds can authenticate. All output goes to stdout, to be captured.
_agh_git() {
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS='' LC_ALL=C git -c credential.helper= "$@" 2>&1
}

# The same with the token, delivered through gh to this one git process.
_agh_git_with_token() {
    local -
    set +x
    GH_TOKEN="${_AGH_TOKEN}" _agh_git -c 'credential.helper=!gh auth git-credential' "$@"
}

# --- fetch ----------------------------------------------------------------------

# agh_fetch <fetch arguments>: only for syncing main, see agc_sync_tier.
# A public origin needs no token, so the first attempt has none. Only when origin asks for a credential
# is the token loaded, origin checked, and the fetch retried with it. The token is dropped afterwards: the
# fetch can have brought a lower tier, so whatever comes next has to look at the settings again.
# Returns 3 with the fallback for a missing or rejected token, 1 for other failures.
agh_fetch() {
    local -
    set +x
    local out tier reason rc=0
    out="$(_agh_git fetch "$@")" || rc=$?
    if [ "${rc}" -ne 0 ] && grep -qE "${_AGH_GIT_AUTH_ERRORS}" <<<"${out}"; then
        tier="$(agc_sync_tier)" || return "${AGH_ERROR}"
        rc=0
        agh_load_token "${tier}" || rc=$?
        if [ "${rc}" -eq "${AGH_NEEDS_HOST}" ]; then
            reason="$(agh_no_token_reason "${tier}")" || return
            _agh_needs_host "${reason}"
            return
        fi
        [ "${rc}" -eq 0 ] || return "${rc}"
        agh_origin_repo >/dev/null || { _AGH_TOKEN=""; return "${AGH_ERROR}"; }
        out="$(_agh_git_with_token fetch "$@")" || rc=$?
    fi
    _agh_show_masked "${out}"
    _AGH_TOKEN=""
    [ "${rc}" -ne 0 ] || return 0
    if grep -qE "${_AGH_GIT_AUTH_ERRORS}" <<<"${out}"; then
        _agh_token_rejected
    else
        _agh_error "could not fetch from origin."
    fi
}

# --- push -----------------------------------------------------------------------

# agh_push [-u|--set-upstream] [-d|--delete] origin <branch>
# Push (or delete) one task/*, plan/* or fix/* branch, fast-forward only. This is an allow list, so
# force options, main/master, tags, HEAD and src:dst refspecs are all refused.
# Returns 3 with the fallback below tier 2, for a missing or rejected token and for a workflow-file
# change, 1 for other failures.
agh_push() {
    local -
    set +x
    local branch out rc=0 delete=0
    local -a options=()
    while [[ "${1:-}" == -* ]]; do
        case "$1" in
            -u | --set-upstream) options+=(-u) ;;
            -d | --delete) delete=1 ;;
            *)
                _agh_error "refusing push option '$1': only -u and --delete are allowed, never a force push."
                return
                ;;
        esac
        shift
    done
    if [ "$#" -ne 2 ] || [ "$1" != origin ]; then
        _agh_error "refusing to push '$*': expected 'origin <branch>'."
        return
    fi
    branch="$2"
    # check-ref-format rejects ':' and globs, so no refspec syntax gets past the prefix match.
    if [[ ! "${branch}" =~ ^(task|plan|fix)/ ]] || ! git check-ref-format "refs/heads/${branch}"; then
        _agh_error "refusing to push '${branch}': agents push only task/*, plan/* and fix/* branches, never main."
        return
    fi
    agh_require_write || return
    agh_origin_repo >/dev/null || return

    # A full refspec, because remote.origin.push could map a bare branch name to another target.
    if [ "${delete}" -eq 1 ]; then
        options=(origin ":refs/heads/${branch}")
    else
        options+=(origin "refs/heads/${branch}:refs/heads/${branch}")
    fi
    out="$(_agh_git_with_token push "${options[@]}")" || rc=$?
    _agh_show_masked "${out}"
    [ "${rc}" -ne 0 ] || return 0
    if grep -qE 'refusing to allow .*workflow' <<<"${out}"; then
        _agh_needs_host "needs host push (workflow files changed)"
    elif grep -qE "${_AGH_GIT_AUTH_ERRORS}" <<<"${out}"; then
        _agh_token_rejected
    else
        _agh_error "git push of '${branch}' failed."
    fi
}
