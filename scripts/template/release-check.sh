#!/usr/bin/env bash
# Checks whether the template can be released as <version> (tpl-043). Template only; `just init-project`
# deletes this folder.
#
#   bash scripts/template/release-check.sh <version>      (1.1.0 or v1.1.0; also `just release-check`)
#
# Run it on the branch of the release PR, after raising version= in .agentic-template;
# release-template.sh runs it again on the commit it is about to tag. It changes nothing, reads committed
# files only (HEAD), and looks up tags on GitHub, not in this checkout. Then it prints a list of open work
# for the human, which never changes the exit code. It uses only bash (3.2 is enough) and git.
# Exit codes: 0 all checks passed, 1 at least one failed.
set -euo pipefail

# shellcheck source=scripts/template/host-release.sh
. "$(dirname "${BASH_SOURCE[0]}")/host-release.sh"

if [ "$#" -ne 1 ] || ! hr_is_version "${1#v}"; then
    die "usage: release-check.sh <version>, for example 1.1.0"
fi
VERSION="${1#v}"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

FAILED=0
problem() { printf 'ERROR: %s\n' "$*" >&2; FAILED=1; }

# head_grep <extended regex> <path>...: matching lines at HEAD as "HEAD:<path>:<line>:<text>".
# No match is fine. The options undo what the user may have set for grep.* and color.*.
head_grep() {
    local pattern="$1" rc=0
    shift
    git --no-pager grep --no-color --no-column --full-name -n -E -e "${pattern}" HEAD -- "$@" || rc=$?
    [ "${rc}" -le 1 ] || die "could not search the files at HEAD."
}

# --- .agentic-template and the release tags --------------------------------------

marker="$(git show HEAD:.agentic-template 2>/dev/null | sed -n 's/^version=//p')" || marker=""
[ "${marker}" = "${VERSION}" ] \
    || problem ".agentic-template at HEAD doesn't say version=${VERSION}, but version=${marker}. Raise it in the release PR and commit it."

highest="$(hr_highest_release_tag)"
if [ -n "${highest}" ] && ! hr_version_is_higher "${VERSION}" "${highest#v}"; then
    problem "${VERSION} is not higher than ${highest}, which is on GitHub."
fi

# --- the base image --------------------------------------------------------------

image="$(git show HEAD:base-image/VERSION | tr -d '[:space:]')" || die "could not read base-image/VERSION at HEAD."
image_tag="base-image/v${image}"
image_commit="$(hr_origin_tag_commit "${image_tag}")"
git rev-parse -q --verify "refs/remotes/origin/main^{commit}" >/dev/null || die "origin/main is not known here. Run: git fetch origin"
if [ -z "${image_commit}" ]; then
    problem "${image_tag} is not on GitHub. Release the image first: bash scripts/template/release-base-image.sh"
elif ! git cat-file -e "${image_commit}^{commit}" 2>/dev/null; then
    problem "${image_tag} points at ${image_commit}, which is not in this checkout. Run: git fetch origin"
else
    git merge-base --is-ancestor "${image_commit}" refs/remotes/origin/main \
        || problem "${image_tag} points at ${image_commit}, which is not on origin/main. If main is newer on GitHub, run: git fetch origin"
    changed="$(git diff --name-only "${image_commit}" HEAD -- base-image)" || die "could not compare base-image/ with ${image_tag}."
    [ -z "${changed}" ] || problem "base-image/ differs from ${image_tag}. Raise base-image/VERSION and release the image first. Changed:
${changed}"
fi

# --- tasks -----------------------------------------------------------------------

# One "<id>|<status>|<tags>|<title>" line per task file. Only the frontmatter counts: it starts with
# '---' on line 1 and ends at the next one.
task_lines() {
    local lines path number text file="" inside=0 id="" state="" tags="" title=""
    lines="$(head_grep '^(---$|(id|status|tags|title):)' 'tasks/*.md' ':(exclude)*/.worklogs/*')" || exit 1
    while IFS=: read -r _ path number text; do
        if [ "${path}" != "${file}" ]; then
            file="${path}" inside=0 id="" state="" tags="" title=""
            [ "${number}:${text}" != "1:---" ] || inside=1
            continue
        fi
        [ "${inside}" -eq 1 ] || continue
        case "${text}" in
            ---) printf '%s|%s|%s|%s\n' "${id}" "${state}" "${tags}" "${title}"; inside=0 ;;
            id:*) id="$(unquoted "${text#*:}")" ;;
            status:*) state="$(unquoted "${text#*:}")" ;;
            tags:*) tags="$(unquoted "${text#*:}")" ;;
            title:*) title="$(unquoted "${text#*:}")" ;;
        esac
    done <<<"${lines}"
}

# The value without surrounding spaces and without double quotes; '|' separates the fields above.
unquoted() {
    local value="${1//\"/}"
    value="${value//|//}"
    value="${value#"${value%%[![:space:]]*}"}"
    printf '%s' "${value%"${value##*[![:space:]]}"}"
}

tasks="$(task_lines)"
open_tasks=""
while IFS='|' read -r id state tags title; do
    case "${state}" in
        in-progress | in-review) problem "task ${id} is ${state}: main never holds such a task (ADR-0006)." ;;
        "" | completed | cancelled) continue ;;
    esac
    # Tags as ",a,b," without spaces, so that only whole tags match.
    tags="${tags//[][ ]/}"
    case ",${tags}," in
        *,base-image,* | *,human,*) open_tasks+="  ${id} (${state}): ${title}"$'\n' ;;
    esac
done <<<"${tasks}"

# --- the list for the human ------------------------------------------------------

# status_lines <regex after "Status:"> <path>...: "  <path>: <status line>" for documents whose first
# status line matches.
status_lines() {
    local pattern="$1" lines path text file=""
    shift
    lines="$(head_grep '^\* \*\*Status:\*\*' "$@")" || exit 1
    while IFS=: read -r _ path _ text; do
        [ "${path}" != "${file}" ] || continue
        file="${path}"
        text="${text#*"Status:** "}"
        [[ ! "${text}" =~ ${pattern} ]] || printf '  %s: %s\n' "${path}" "${text}"
    done <<<"${lines}"
}

# Worklogs in which more lines start with FOLLOW-UP: than with PROMOTED:, with all their FOLLOW-UP lines.
# The texts are not compared, because a PROMOTED line often shortens or rewords the entry.
open_follow_ups() {
    local lines path text file="" entries="" open=0
    lines="$(head_grep '^(FOLLOW-UP|PROMOTED):' 'tasks/*/.worklogs/*.md' 'tasks/.worklogs/*.md')" || exit 1
    # The empty line at the end closes the last file.
    while IFS=: read -r _ path _ text; do
        if [ "${path}" != "${file}" ]; then
            [ "${open}" -le 0 ] || printf '  %s\n%s' "${file}" "${entries}"
            file="${path}" entries="" open=0
        fi
        case "${text}" in
            FOLLOW-UP:*) open=$((open + 1)) entries+="    ${text}"$'\n' ;;
            PROMOTED:*) open=$((open - 1)) ;;
        esac
    done <<<"${lines}"$'\n'
}

section() {
    printf '\n%s\n' "$1"
    if [ -n "$2" ]; then printf '%s\n' "${2%$'\n'}"; else printf '  none\n'; fi
}

specs="$(status_lines '^(Draft|Approved)' 'docs/specs/*.md' ':(exclude)docs/specs/0000-template.md')"
adrs="$(status_lines 'not implemented yet' 'docs/adr/[0-9]*.md' ':(exclude)docs/adr/0000-template.md')"
follow_ups="$(open_follow_ups)"

printf 'Open work, for you to judge (it does not block the release):\n'
section "Tasks tagged base-image or human" "${open_tasks}"
section "Specs that are Draft or Approved" "${specs}"
section "ADRs that are not implemented yet" "${adrs}"
section "FOLLOW-UP entries of worklogs with fewer PROMOTED entries" "${follow_ups}"
printf '\n'

[ "${FAILED}" -eq 0 ] || exit 1
info "All release checks for ${VERSION} passed (${image_tag}, last release: ${highest:-none})."
