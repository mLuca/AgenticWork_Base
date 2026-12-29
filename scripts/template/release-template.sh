#!/usr/bin/env bash
# Tags the tip of origin/main as template release v<version> and drafts its GitHub Release (ADR-0007,
# tpl-043). Template only; `just init-project` deletes this folder.
#
#   bash scripts/template/release-template.sh [--dry-run] <version>
#
#   --dry-run   run every check and print the plan; create neither the tag nor the release
#
# The human runs it on the host with their own `gh` login, which needs admin rights, after the PR that
# raised version= in .agentic-template is merged. It uses only bash (3.2 is enough), git and gh, so Git
# Bash on Windows works. The branch and the uncommitted changes of this checkout don't matter.
# Exit codes: 0 done, 1 error.
set -euo pipefail

# shellcheck source=scripts/template/host-release.sh
. "$(dirname "${BASH_SOURCE[0]}")/host-release.sh"

usage() { die "usage: release-template.sh [--dry-run] <version>, for example 1.1.0"; }

DRY_RUN=0 VERSION=""
# Not `for arg in "$@"`: with `set -u`, bash 4.0 stops there when there are no arguments.
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        *)
            if [ -n "${VERSION}" ] || ! hr_is_version "${1#v}"; then usage; fi
            VERSION="${1#v}"
            ;;
    esac
    shift
done
[ -n "${VERSION}" ] || usage
TAG="v${VERSION}"

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
hr_init "git gh"
hr_require_admin
info "Releasing ${HR_REPO} ${TAG} as ${HR_LOGIN}$([ "${DRY_RUN}" -eq 0 ] || echo " (dry run: nothing is tagged or released)")"
hr_require_tag_ruleset "refs/tags/v*"

hr_fetch_origin
COMMIT="$(git rev-parse "refs/remotes/origin/main^{commit}")"

# --- the checks of the release commit --------------------------------------------

# A clone, not a worktree: .git/worktrees holds paths from inside the container. Its origin would be this
# checkout, with this checkout's tags and its local main, so both are set to what GitHub has.
src="${HR_TMP}/src"
url="$(git remote get-url origin)" || die "this checkout has no remote 'origin'."
git clone -q --shared --no-checkout "$(git rev-parse --show-toplevel)" "${src}" || die "could not clone this checkout."
git -C "${src}" remote set-url origin "${url}"
git -C "${src}" update-ref refs/remotes/origin/main "${COMMIT}"
git -C "${src}" checkout -q --detach "${COMMIT}" || die "could not check out ${COMMIT}."
report="$(bash "${src}/scripts/template/release-check.sh" "${VERSION}")" || die "${COMMIT} can't be released as ${TAG}. No tag was created."

hr_check_local_tag "${TAG}" "${COMMIT}"
hr_require_main_checks "${COMMIT}"
PREVIOUS="$(hr_highest_release_tag)"

# --- tag and release -------------------------------------------------------------

release=(gh release create "${TAG}" --repo "${HR_REPO}" --verify-tag --draft --generate-notes)
# v1.0.0 has no GitHub Release, so without this GitHub would list every PR since the beginning.
[ -z "${PREVIOUS}" ] || release+=(--notes-start-tag "${PREVIOUS}")

cat <<EOF

${report}

  Version   ${VERSION}
  Commit    $(git --no-pager show -s --no-show-signature --format='%H (%s)' "${COMMIT}")
  Previous  ${PREVIOUS:-none}

EOF

if [ "${DRY_RUN}" -eq 1 ]; then
    info "would tag ${COMMIT} as ${TAG} and push the tag, after you confirm it"
    info "would then run: ${release[*]}"
    exit 0
fi

hr_confirm_and_tag "${TAG}" "${COMMIT}"
draft="$("${release[@]}")" || die "${TAG} is on GitHub, but its release could not be created. The tag stays. To try again, run:
  ${release[*]}"
info "Draft release: ${draft}"
info "Edit its notes there and publish it."
