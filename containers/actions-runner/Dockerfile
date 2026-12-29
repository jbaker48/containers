# actions-runner: the falcondev-oss GitHub Actions runner plus the system libraries and fonts that
# Playwright's Chromium needs. Chromium itself is not included: its version follows each project's
# lockfile, and CI caches it.
#
# GitHub rejects runners that fall too far behind the latest release, so merge updates to the
# runner image promptly. The published tag is this version.
FROM node:22-bookworm-slim@sha256:c88745c2d38bc82ba20d2bdfdb18423b1d2b8968dbcfc6dbae140044ed14b31e AS node

FROM ghcr.io/falcondev-oss/actions-runner:2.338.2@sha256:462ebdbc95fabf0bdf264ffe02ff5182665c6d99ac0f870b67d7f649c1ef1746

ARG PLAYWRIGHT_VERSION=1.62.1

LABEL org.opencontainers.image.source="https://github.com/jbaker48/containers"

USER root

# Node is mounted for this step only; workflows install their own.
RUN --mount=type=bind,from=node,source=/usr/local,target=/mnt/node \
    --mount=type=tmpfs,target=/root/.npm \
    set -eux; \
    export PATH="/mnt/node/bin:${PATH}" DEBIAN_FRONTEND=noninteractive; \
    npx --yes "playwright@${PLAYWRIGHT_VERSION}" install-deps chromium; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

USER runner
