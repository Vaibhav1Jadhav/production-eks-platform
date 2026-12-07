# ==============================================================================
# Multi-Stage, Reproducible Container Build for sample-api
# ==============================================================================
# Base image pinned to verified official multi-arch OCI index digest:
#   Source: docker-library/repo-info (repos/python/remote/3.11-slim-bookworm.md)
#           & registry-1.docker.io/v2/library/python/manifests/3.11-slim-bookworm
#   Python: 3.11.18 on Debian 12 (Bookworm)
# ==============================================================================

FROM python:3.11-slim-bookworm@sha256:ef56ae98435cc40d8a27020b0b32a9941515acd5840f0fba34858bb34dd362d1 AS builder

WORKDIR /build

COPY app.py /build/app.py

# Validate Python syntax and probe/HTTP semantics during build without leaving
# bytecode artifacts in the runtime image layer.
RUN python -B -m py_compile /build/app.py && \
    python -B /build/app.py --test-mode && \
    mkdir -p /staging && \
    cp /build/app.py /staging/app.py

# ------------------------------------------------------------------------------
# Runtime Stage: Minimal Non-Root Execution Surface
# ------------------------------------------------------------------------------
FROM python:3.11-slim-bookworm@sha256:ef56ae98435cc40d8a27020b0b32a9941515acd5840f0fba34858bb34dd362d1 AS runtime

ARG BUILD_REVISION="local-dev"
ARG BUILD_DATE="unknown"
ARG IMAGE_VERSION="1.0.0"

LABEL org.opencontainers.image.title="sample-api" \
      org.opencontainers.image.description="Immutable reference workload for Kubernetes probes and artifact promotion" \
      org.opencontainers.image.source="https://github.com/Vaibhav1Jadhav/production-eks-platform" \
      org.opencontainers.image.revision="${BUILD_REVISION}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.version="${IMAGE_VERSION}"

WORKDIR /app

# Ensure Python output is unbuffered and prevents writing bytecode files (.pyc)
# to maintain compatibility with read-only root filesystems.
# Environment-specific config (e.g. ENVIRONMENT, LOG_LEVEL) is NEVER baked here;
# it is injected externally per environment via Kubernetes ConfigMaps.
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PORT=8080

# Patch Debian security updates, remove unused packaging tools (zero runtime pip deps),
# and create unprivileged application user (UID/GID 10001 matches Kubernetes PodSecurityContext)
# hadolint ignore=DL3005
RUN apt-get update && \
    apt-get upgrade -y --no-install-recommends && \
    rm -rf /var/lib/apt/lists/* && \
    python -m pip uninstall -y pip setuptools wheel && \
    groupadd -g 10001 appgroup && \
    useradd -u 10001 -g appgroup -s /sbin/nologin -M appuser

# Copy verified application entrypoint from builder stage
COPY --from=builder --chown=10001:10001 /staging/app.py /app/app.py

USER 10001:10001

EXPOSE 8080

# Container-level healthcheck for non-Kubernetes Docker runtimes (uses stdlib only)
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/health', timeout=2)"]

ENTRYPOINT ["python", "/app/app.py"]
