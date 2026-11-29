#!/usr/bin/env bash
# Builds the shared AgenticWork base image as agentic-work-base:<version> and :latest.
# <version> defaults to the contents of base-image/VERSION (bump it whenever the Dockerfile changes).
# Refuses to overwrite an existing version tag unless --force is given, so a pinned tag
# in a project's .devcontainer/Dockerfile can never silently change underneath it.
#
# Usage: ./scripts/build-base-image.sh [VERSION] [--force]
set -euo pipefail

IMAGE_NAME="${IMAGE_NAME:-agentic-work-base}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

FORCE=0
VERSION=""
for arg in "$@"; do
  case "${arg}" in
    --force) FORCE=1 ;;
    -*) echo "ERROR: unknown option '${arg}'" >&2; exit 2 ;;
    *) VERSION="${arg}" ;;
  esac
done
VERSION="${VERSION:-$(tr -d '[:space:]' < "${REPO_ROOT}/base-image/VERSION")}"

VERSION_TAG="${IMAGE_NAME}:${VERSION}"
LATEST_TAG="${IMAGE_NAME}:latest"

if [ "${FORCE}" != "1" ] && [ -n "$(docker images -q "${VERSION_TAG}")" ]; then
  echo "ERROR: ${VERSION_TAG} already exists." >&2
  echo "       Bump base-image/VERSION (preferred), or pass --force to rebuild it in place." >&2
  exit 1
fi

echo "==> Building ${VERSION_TAG} (and ${LATEST_TAG}) from ${REPO_ROOT}/base-image ..."
docker build -t "${VERSION_TAG}" -t "${LATEST_TAG}" "${REPO_ROOT}/base-image"
echo "==> Built ${VERSION_TAG} and ${LATEST_TAG} successfully."
echo "    Pin a project to this build via: ARG BASE_IMAGE_TAG=${VERSION}"
