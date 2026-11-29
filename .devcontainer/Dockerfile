# Project-specific devcontainer image layered on top of the shared agent base.
# Prerequisite: build the base image once from ./base-image:
#   .\scripts\build-base-image.ps1   (Windows)
#   ./scripts/build-base-image.sh    (WSL / Linux / macOS)
#
# Tip: pin BASE_IMAGE to a specific version tag (e.g., agentic-work-base:2026.11.29)
# once a project is underway so rebuilding :latest for other projects never surprises this repo.

ARG BASE_IMAGE=agentic-work-base:latest
FROM ${BASE_IMAGE}

# ==============================================================================
# Add your project's language toolchain below (keep agent tooling in base-image)
# ==============================================================================
# USER root
#
# Example — Python (uv):
#   RUN curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin sh
#
# Example — Rust:
#   RUN apt-get update && apt-get install -y --no-install-recommends build-essential pkg-config libssl-dev && rm -rf /var/lib/apt/lists/*
#   USER dev
#   RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
#   ENV PATH="/home/dev/.cargo/bin:${PATH}"
#
# Example — Go:
#   COPY --from=golang:1.24-bookworm /usr/local/go /usr/local/go
#   ENV PATH="/usr/local/go/bin:/home/dev/go/bin:${PATH}"
#
# USER dev
