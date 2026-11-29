#!/usr/bin/env bash
set -euo pipefail

TAG="${1:-agentic-work-base:latest}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> Building ${TAG} from ${REPO_ROOT}/base-image ..."
docker build -t "${TAG}" "${REPO_ROOT}/base-image"
echo "==> Built ${TAG} successfully."
