#!/usr/bin/env bash
# Shared checks for the template's release scripts, which the human runs on the host (tpl-041).
# release-check.sh also runs in the container; it calls only the functions that need nothing but git.
# Source it from a script that runs under `set -euo pipefail`; it defines functions and runs nothing:
#
#   . "$(dirname "${BASH_SOURCE[0]}")/host-release.sh"
#   hr_init "git gh"                              # host only, tools, temporary folder in $HR_TMP
#   hr_require_admin                              # sets HR_LOGIN and HR_REPO
#   hr_fetch_origin
#   hr_require_tag_ruleset "refs/tags/v*"
#   hr_require_check "${commit}" "Some CI job"    # or hr_require_main_checks "${commit}"
#   hr_confirm_and_tag "v1.2.3" "${commit}"
#
# It uses only bash (3.2 is enough), git and gh, so Git Bash on Windows works. Every function ends the
# script with exit code 1 when its condition doesn't hold.

HR_TMP="" HR_LOGIN="" HR_REPO=""

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }

# hr_init <tools>: refuse the container, require the tools (separated by spaces), create $HR_TMP.
hr_init() {
    local tool
    [ "${AGENTIC_WORK_CONTAINER:-}" != 1 ] || die "run this on the host, with your own gh login (it needs admin rights). Your admin login must not enter the container."
    for tool in $1; do
        command -v "${tool}" >/dev/null 2>&1 || die "${tool} not found in PATH."
    done
    HR_TMP="$(mktemp -d)" || die "could not create a temporary folder."
    trap '[ -z "${HR_TMP}" ] || rm -rf -- "${HR_TMP}"' EXIT
}

# --- GitHub ----------------------------------------------------------------------

# _hr_api <gh api arguments>: set OUT to the answer; on failure set ERR to gh's message and return 1.
OUT="" ERR=""
_hr_api() {
    ERR=""
    OUT="$(gh api "$@" 2>"${HR_TMP}/gh-error")" || {
        ERR="$(cat "${HR_TMP}/gh-error")"
        return 1
    }
}

# Require a gh login with admin rights on the repository that `origin` names; set HR_LOGIN and HR_REPO.
hr_require_admin() {
    local repo_info role url name
    _hr_api user --jq .login || die "gh has no working login: ${ERR}
Run: gh auth login"
    HR_LOGIN="${OUT}"
    # One word each; an empty role (no access) is printed as NONE.
    repo_info="$(gh repo view --json nameWithOwner,viewerPermission \
        --jq '[.nameWithOwner, (.viewerPermission | if . == null or . == "" then "NONE" else . end)] | join(" ")')" \
        || die "gh could not find the GitHub repository of this checkout."
    read -r HR_REPO role <<<"${repo_info}"

    # The checks ask gh's repository, but the tag goes to origin. In a fork, gh may use the parent.
    # The configured URL, not `git remote get-url`: that one applies url.*.insteadOf.
    url="$(git config --get remote.origin.url | tr '[:upper:]' '[:lower:]')" || die "this checkout has no remote 'origin'."
    url="${url%/}"
    name="$(tr '[:upper:]' '[:lower:]' <<<"${HR_REPO}")"
    case "${url%.git}" in
        *[/:]"${name}") ;;
        *) die "gh uses ${HR_REPO}, but origin is ${url}. Run: gh repo set-default <owner>/<repository of origin>" ;;
    esac
    [ "${role}" = ADMIN ] || die "${HR_LOGIN} has the role ${role} on ${HR_REPO}, but this needs admin rights."
}

# hr_require_tag_ruleset <ref pattern>: an active ruleset must block updates and deletion of these tags.
# Its bypass actors are printed, not refused. A pattern that only matches the same tags doesn't count.
hr_require_tag_ruleset() {
    local ids id
    _hr_api --paginate "repos/${HR_REPO}/rulesets?includes_parents=false&per_page=100" \
        --jq '.[] | select(.target == "tag" and .enforcement == "active") | .id' || die "could not list the rulesets: ${ERR}"
    ids="${OUT}"
    for id in ${ids}; do
        _hr_api "repos/${HR_REPO}/rulesets/${id}" --jq '
            select(.enforcement == "active")
            | select(.conditions.ref_name | (.include | any(. == "'"$1"'" or . == "~ALL")) and ((.exclude // []) == []))
            | select((.rules | any(.type == "update")) and (.rules | any(.type == "deletion")))
            | "\(.name): active, bypass actors: " + ((.bypass_actors // [])
                | map("\(.actor_type) \(.actor_id // "-") (\(.bypass_mode))") | join(", ") | if . == "" then "none" else . end)' \
            || die "could not read ruleset ${id}: ${ERR}"
        if [ -n "${OUT}" ]; then
            info "Ruleset ${OUT}"
            return 0
        fi
    done
    die "no active ruleset on GitHub blocks both updates and deletion of $1. Run: bash scripts/setup-github.sh"
}

# hr_require_check <commit> <name>: the latest GitHub Actions run of this check on the commit succeeded.
hr_require_check() {
    local query="${2// /%20}"
    query="${query//&/%26}"
    # A rerun that is still queued has no start time; it counts as the latest.
    _hr_api "repos/${HR_REPO}/commits/$1/check-runs?check_name=${query}&per_page=100" --jq '
        [.check_runs[] | select(.name == "'"$2"'" and .app.slug == "github-actions")]
        | max_by(.started_at // "9999")
        | if . == null then "missing" elif .status != "completed" then "pending" else .conclusion end' \
        || die "could not read the checks of $1: ${ERR}"
    case "${OUT}" in
        success) info "Check '$2' succeeded on ${1:0:12}" ;;
        missing) die "the check '$2' hasn't run on commit $1. See https://github.com/${HR_REPO}/commit/$1" ;;
        pending) die "the check '$2' is still running on commit $1. Wait for it, then try again." ;;
        *) die "the check '$2' on commit $1 ended with: ${OUT}. See https://github.com/${HR_REPO}/commit/$1" ;;
    esac
}

# hr_require_main_checks <commit>: every check that the rulesets require on main succeeded on the commit,
# and the latest run of every other check there is neither pending nor failed. A check that didn't run
# at all is fine unless it is required.
hr_require_main_checks() {
    local names name runs app state key last="" last_state="" bad=""
    _hr_api --paginate "repos/${HR_REPO}/rules/branches/main" --jq '.[] | select(.type == "required_status_checks")
        | .parameters.required_status_checks[].context' || die "could not read the rules of main: ${ERR}"
    names="$(sort -u <<<"${OUT}")"
    # An empty list must not count as "all succeeded".
    [ -n "${names}" ] || die "no required checks found in the rules of main. Run: bash scripts/setup-github.sh"
    while IFS= read -r name; do
        hr_require_check "$1" "${name}"
    done <<<"${names}"

    # gh applies the filter page by page, so the latest run per check is found here: sorted, it is the last
    # line of its app and name. A queued run has no start time; it counts as the latest.
    _hr_api --paginate "repos/${HR_REPO}/commits/$1/check-runs?per_page=100" --jq '.check_runs[]
        | [.app.slug, .name, (.started_at // "9999"), (if .status != "completed" then "pending" else .conclusion // "unknown" end)]
        | join("\t")' || die "could not read the checks of $1: ${ERR}"
    runs="$(LC_ALL=C sort <<<"${OUT}")"
    # The empty line at the end closes the last check.
    while IFS=$'\t' read -r app name _ state; do
        key="${app}: ${name}"
        if [ "${key}" != "${last}" ]; then
            case "${last_state}" in
                "" | success | skipped | neutral) ;;
                *) bad+="  ${last} (${last_state})"$'\n' ;;
            esac
        fi
        last="${key}" last_state="${state}"
    done <<<"${runs}"$'\n'
    [ -z "${bad}" ] || die "other checks on commit $1 are pending or failed:
${bad}See https://github.com/${HR_REPO}/commit/$1"
    info "No other check on ${1:0:12} is pending or failed"
}

# --- versions --------------------------------------------------------------------

# hr_is_version <text>: is it X.Y.Z, without leading zeros?
hr_is_version() { [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; }

# hr_version_is_higher <a> <b>: is version <a> higher than <b>? Each is X.Y.Z, or X.Y.Z-<suffix>, which
# is lower than the same version without a suffix.
hr_version_is_higher() {
    local i
    local -a a b
    IFS=. read -r -a a <<<"${1%%-*}"
    IFS=. read -r -a b <<<"${2%%-*}"
    for i in 0 1 2; do
        [ "${a[i]}" -eq "${b[i]}" ] || { [ "${a[i]}" -gt "${b[i]}" ]; return; }
    done
    [ "${1%%-*}" = "$1" ] && [ "${2%%-*}" != "$2" ]
}

# Print the highest vX.Y.Z or vX.Y.Z-<suffix> tag on origin; empty if there is none.
hr_highest_release_tag() {
    local refs ref highest=""
    refs="$(git ls-remote --tags --refs origin "refs/tags/v*")" || die "could not read the tags of origin."
    while read -r _ ref; do
        ref="${ref#refs/tags/v}"
        hr_is_version "${ref%%-*}" || continue
        if [ -z "${highest}" ] || hr_version_is_higher "${ref}" "${highest}"; then highest="${ref}"; fi
    done <<<"${refs}"
    [ -z "${highest}" ] || printf 'v%s\n' "${highest}"
}

# --- git -------------------------------------------------------------------------

# Update refs/remotes/origin/main. A shallow clone is refused: its history hides older commits.
hr_fetch_origin() {
    [ "$(git rev-parse --is-shallow-repository)" = false ] || die "this is a shallow clone. Run: git fetch --unshallow"
    git fetch -q origin || die "could not fetch origin."
    git rev-parse -q --verify "refs/remotes/origin/main^{commit}" >/dev/null || die "origin has no 'main' branch."
}

# hr_origin_tag_commit <tag>: print the commit the tag points at on origin; empty if it isn't there.
hr_origin_tag_commit() {
    local refs sha ref commit=""
    refs="$(git ls-remote --tags origin "refs/tags/$1" "refs/tags/$1^{}")" || die "could not read the tags of origin."
    while read -r sha ref; do
        case "${ref}" in
            "refs/tags/$1") [ -n "${commit}" ] || commit="${sha}" ;;
            "refs/tags/$1^{}") commit="${sha}" ;; # what an annotated tag points at
        esac
    done <<<"${refs}"
    printf '%s\n' "${commit}"
}

# hr_check_local_tag <tag> <commit>: a local tag of that name must be absent or point at the commit.
hr_check_local_tag() {
    local commit
    git show-ref --verify --quiet "refs/tags/$1" || return 0
    commit="$(git rev-parse -q --verify "refs/tags/$1^{commit}")" || commit="something that is not a commit"
    [ "${commit}" = "$2" ] || die "the local tag $1 points at ${commit}, not at $2. It isn't on GitHub; if nobody needs it, run: git tag -d $1"
}

# hr_confirm_and_tag <tag> <commit>: ask the human to type the tag name, then create the tag and push
# only that. There is no way around the question: the ruleset makes a pushed tag permanent.
hr_confirm_and_tag() {
    local answer created=0
    printf 'A pushed tag cannot be moved or deleted. To tag %s, type the tag name (%s): ' "${2:0:12}" "$1"
    IFS= read -r answer || { printf '\n'; die "no answer. No tag was created."; }
    [ "${answer}" = "$1" ] || die "the answer is not $1. No tag was created."

    hr_check_local_tag "$1" "$2"
    # Lightweight and alone, whatever tag.gpgSign and push.followTags say.
    if ! git show-ref --verify --quiet "refs/tags/$1"; then
        git -c tag.gpgSign=false tag "$1" "$2" || die "could not create the tag $1."
        created=1
    fi
    git push --no-follow-tags origin "refs/tags/$1" || {
        [ "${created}" -eq 0 ] || git tag -d "$1" >/dev/null || true
        die "could not push $1. Fix the cause and run this again."
    }
    info "Tagged ${2:0:12} as $1 on GitHub"
}
