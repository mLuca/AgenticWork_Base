#!/usr/bin/env bash
# Builds the base image from its release commit, verifies the labels and pushes the tag
# base-image/v<VERSION> (ADR-0007). Template only; `just init-project` deletes this folder.
#
#   bash scripts/template/release-base-image.sh [--dry-run] [--force]
#
#   --dry-run   run every check and print the plan; don't build, tag or push
#   --force     rebuild the image even if this version exists locally
#
# The human runs it on the host with their own `gh` login, which needs admin rights. It uses only bash
# (3.2 is enough), git, gh and docker, so Git Bash on Windows works. The release commit is the merge on
# main that last changed base-image/VERSION. It is built from a temporary clone, so the branch and the
# uncommitted changes of this checkout don't matter. Exit codes: 0 done or nothing to do, 1 error.
set -euo pipefail

# shellcheck source=scripts/template/host-release.sh
. "$(dirname "${BASH_SOURCE[0]}")/host-release.sh"

IMAGE=agentic-work-base
SMOKE_BUILD="Build and verify agentic-work-base"

DRY_RUN=0 FORCE=0
# Not `for arg in "$@"`: with `set -u`, bash 4.0 stops there when there are no arguments.
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --force) FORCE=1 ;;
        *) die "usage: release-base-image.sh [--dry-run] [--force]" ;;
    esac
    shift
done

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
hr_init "git gh docker"
hr_require_admin
info "Releasing the base image of ${HR_REPO} as ${HR_LOGIN}$([ "${DRY_RUN}" -eq 0 ] || echo " (dry run: nothing is built or tagged)")"

# --- which commit and version ----------------------------------------------------

hr_fetch_origin
# --first-parent finds the merge commit, which the base-image/v* tags point at, not the branch's commit.
COMMIT="$(git rev-list --first-parent -n 1 refs/remotes/origin/main -- base-image/VERSION)"
[ -n "${COMMIT}" ] || die "no commit on origin/main changed base-image/VERSION."
VERSION="$(git show "${COMMIT}:base-image/VERSION" | tr -d '[:space:]')" || die "could not read base-image/VERSION at ${COMMIT}."
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "base-image/VERSION at ${COMMIT} is not X.Y.Z: '${VERSION}'."
TAG="base-image/v${VERSION}"
REF="${IMAGE}:${VERSION}"
info "Version ${VERSION}, release commit $(git --no-pager show -s --no-show-signature --format='%H (%s)' "${COMMIT}")"

if [ "$(git rev-parse "${COMMIT}:base-image")" != "$(git rev-parse refs/remotes/origin/main:base-image)" ]; then
    die "base-image/ changed on main after ${COMMIT}, without a version bump:
$(git diff --name-only "${COMMIT}" refs/remotes/origin/main -- base-image)
Raise base-image/VERSION in a PR first."
fi

# --- checks before the build -----------------------------------------------------

tagged="$(hr_origin_tag_commit "${TAG}")"
if [ "${tagged}" = "${COMMIT}" ]; then
    info "${TAG} is already on GitHub at this commit: nothing to do."
    exit 0
fi
[ -z "${tagged}" ] || die "${TAG} is already on GitHub, at ${tagged} instead of ${COMMIT}. Raise base-image/VERSION in a PR."
hr_check_local_tag "${TAG}" "${COMMIT}"
hr_require_tag_ruleset "refs/tags/base-image/v*"
hr_require_check "${COMMIT}" "${SMOKE_BUILD}"

# Print "<revision>|<version>" from the image's labels.
image_labels() {
    docker image inspect --format \
        '{{ index .Config.Labels "org.opencontainers.image.revision" }}|{{ index .Config.Labels "org.opencontainers.image.version" }}' "${REF}"
}

image_id="$(docker images -q "${REF}")" || die "Docker doesn't answer. Is it running?"
BUILD=1
if [ -n "${image_id}" ] && [ "${FORCE}" -eq 0 ]; then
    labels="$(image_labels)" || die "could not read the labels of ${REF}."
    [ "${labels}" = "${COMMIT}|${VERSION}" ] || die "${REF} exists, but was built from another commit or version.
  its labels (revision|version): ${labels}
  expected:                      ${COMMIT}|${VERSION}
Run this again with --force to rebuild it from the release commit. That replaces the local image."
    info "${REF} already exists with the right labels; it is not built again"
    BUILD=0
fi

if [ "${DRY_RUN}" -eq 1 ]; then
    [ "${BUILD}" -eq 0 ] || info "would build ${REF} from ${COMMIT}"
    info "would tag ${COMMIT} as ${TAG} and push the tag, after you confirm it"
    exit 0
fi

# --- build -----------------------------------------------------------------------

if [ "${BUILD}" -eq 1 ]; then
    # A clone, not a worktree: .git/worktrees holds paths from inside the container.
    src="${HR_TMP}/src"
    git clone -q --shared --no-checkout "$(git rev-parse --show-toplevel)" "${src}" || die "could not clone this checkout."
    git -C "${src}" checkout -q --detach "${COMMIT}" || die "could not check out ${COMMIT}."
    build_args=""
    [ "${FORCE}" -eq 0 ] || build_args=--force
    # Always with an argument, because the build script loops over "$@" (see above).
    IMAGE_NAME="${IMAGE}" bash "${src}/scripts/build-base-image.sh" "${VERSION}" ${build_args:+"${build_args}"} \
        || die "the build failed. No tag was created."
fi

labels="$(image_labels)" || die "could not read the labels of ${REF}. No tag was created."
[ "${labels}" = "${COMMIT}|${VERSION}" ] || die "${REF} has the wrong labels. No tag was created.
  its labels (revision|version): ${labels}
  expected:                      ${COMMIT}|${VERSION}"

# --- tag -------------------------------------------------------------------------

cat <<EOF2

  Version   ${VERSION}
  Commit    $(git --no-pager show -s --no-show-signature --format='%H (%s)' "${COMMIT}")
  Image     ${REF}
  Labels    revision=${labels%|*} version=${labels#*|}

EOF2
hr_confirm_and_tag "${TAG}" "${COMMIT}"
