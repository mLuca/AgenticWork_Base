#!/usr/bin/env bash
# Builds the shared AgenticWork base image as agentic-work-base:<version> and :latest.
# <version> defaults to the contents of base-image/VERSION (bump it whenever the Dockerfile changes).
# Refuses to overwrite an existing version tag unless --force is given, so a pinned tag
# in a project's .devcontainer/Dockerfile can never silently change underneath it.
# The image is stamped with OCI labels org.opencontainers.image.{revision,version} (ADR-0007) so a
# local tag can be traced back to the exact template commit it was built from.
#
# Usage: ./scripts/build-base-image.sh [VERSION] [--force] [--no-cache]
set -euo pipefail

IMAGE_NAME="${IMAGE_NAME:-agentic-work-base}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

FORCE=0
NO_CACHE=""
VERSION=""
for arg in "$@"; do
  case "${arg}" in
    --force) FORCE=1 ;;
    --no-cache) NO_CACHE=1 ;;
    -*) echo "ERROR: unknown option '${arg}'" >&2; exit 2 ;;
    *)
      [ -z "${VERSION}" ] || { echo "ERROR: more than one version given: '${VERSION}' and '${arg}'" >&2; exit 2; }
      VERSION="${arg}"
      ;;
  esac
done
VERSION="${VERSION:-$(tr -d '[:space:]' < "${REPO_ROOT}/base-image/VERSION")}"

REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)" || {
  echo "ERROR: cannot read the git revision of ${REPO_ROOT} (build from a git checkout of the template)." >&2
  exit 1
}
if [ -n "$(git -C "${REPO_ROOT}" status --porcelain -- base-image)" ]; then
  echo "WARNING: base-image/ has uncommitted changes; the revision label (${REVISION}) will not match the build context." >&2
fi

VERSION_TAG="${IMAGE_NAME}:${VERSION}"
LATEST_TAG="${IMAGE_NAME}:latest"

if [ "${FORCE}" != "1" ] && [ -n "$(docker images -q "${VERSION_TAG}")" ]; then
  echo "ERROR: ${VERSION_TAG} already exists." >&2
  echo "       Bump base-image/VERSION (preferred), or pass --force to rebuild it in place." >&2
  exit 1
fi

echo "==> Building ${VERSION_TAG} (and ${LATEST_TAG}) from ${REPO_ROOT}/base-image ..."
docker build ${NO_CACHE:+--no-cache} \
  --label "org.opencontainers.image.revision=${REVISION}" \
  --label "org.opencontainers.image.version=${VERSION}" \
  -t "${VERSION_TAG}" -t "${LATEST_TAG}" \
  "${REPO_ROOT}/base-image"
echo "==> Built ${VERSION_TAG} and ${LATEST_TAG} successfully."
echo "    Pin a project to this build via: ARG BASE_IMAGE_TAG=${VERSION}"
