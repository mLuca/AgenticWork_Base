#!/usr/bin/env bash
set -euo pipefail

IMAGE_NAME="${IMAGE_NAME:-agentic-work-base}"
VERSION="${1:-$(date +%Y.%m.%d)}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

VERSION_TAG="${IMAGE_NAME}:${VERSION}"
LATEST_TAG="${IMAGE_NAME}:latest"

echo "==> Building ${VERSION_TAG} (and ${LATEST_TAG}) from ${REPO_ROOT}/base-image ..."
docker build -t "${VERSION_TAG}" -t "${LATEST_TAG}" "${REPO_ROOT}/base-image"
echo "==> Built ${VERSION_TAG} and ${LATEST_TAG} successfully."
echo "    Pin a project to this build via: ARG BASE_IMAGE_TAG=${VERSION}"
