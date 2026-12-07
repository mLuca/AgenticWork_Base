# Project-specific devcontainer image layered on top of the shared agent base.
# Prerequisite: build the base image once from ./base-image:
#   .\scripts\build-base-image.ps1   (Windows)
#   ./scripts/build-base-image.sh    (WSL / Linux / macOS)
#
# Pin BASE_IMAGE_TAG to a specific versioned tag (built by scripts/build-base-image.*) so
# rebuilding :latest for other projects never surprises this repo. Keep it equal to
# base-image/VERSION (`just check-template` enforces this in the template; projects created
# from the template should bump it deliberately when they adopt a newer base image).

# BASE_IMAGE names the image; switching to a published registry image later (ADR-0007) only changes it.
ARG BASE_IMAGE=agentic-work-base
ARG BASE_IMAGE_TAG=0.2.3
FROM ${BASE_IMAGE}:${BASE_IMAGE_TAG}

# Mount point of the per-project git identity volume (devcontainer.json, ADR-0011). Created as
# `dev` so the new named volume inherits dev ownership; keep it before any `USER root` below.
RUN mkdir -p /home/dev/.config/git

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
