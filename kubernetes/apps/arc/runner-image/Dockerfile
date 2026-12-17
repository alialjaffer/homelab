ARG BASE_IMAGE=ghcr.io/actions/actions-runner@sha256:0ce3288e48b012a83685998f683a2ae0cbd284fa722c090dda0af5443215cf30
FROM ${BASE_IMAGE}

USER root

# Toolchain artifacts are hosted in R2 and served from Cloudflare's edge, which
# measured 4-10 MB/s here against 0.2-0.9 MB/s from GitHub's CDN on the same LTE
# link. Nothing is fetched from GitHub at build time.
ARG ARTIFACT_BASE=https://881a1bbc837d9267838abe31ea386ef7.r2.cloudflarestorage.com
ARG R2_BUCKET=homelab-longhorn
ARG GO_VERSION=1.27.3
ARG NODE_VERSION=22.23.4
ARG GH_VERSION=2.103.3
ARG KUBECTL_VERSION=1.36.2
ARG PARTS=8

LABEL org.opencontainers.image.title="homelab ARC toolchain" \
      org.opencontainers.image.description="actions-runner with Go, Node, Python, gcc, Playwright, gh and kubectl" \
      io.homelab.toolchain.go="${GO_VERSION}" \
      io.homelab.toolchain.node="${NODE_VERSION}" \
      io.homelab.toolchain.gh="${GH_VERSION}" \
      io.homelab.toolchain.kubectl="${KUBECTL_VERSION}"

ENV GOPATH=/home/runner/go \
    GOMODCACHE=/home/runner/go/pkg/mod \
    PLAYWRIGHT_BROWSERS_PATH=/home/runner/.cache/ms-playwright \
    RUNNER_TOOL_CACHE=/opt/hostedtoolcache \
    AGENT_TOOLSDIRECTORY=/opt/hostedtoolcache

# gcc/libc6-dev for cgo (-race), python3 for scripts, and the electron-builder
# Linux packaging tools used by fai's release workflow.
RUN apt-get update && apt-get install -y --no-install-recommends \
      gcc libc6-dev make pkg-config python3 python3-venv ca-certificates curl xz-utils \
      fakeroot rpm libarchive-tools openssh-client unzip \
    && rm -rf /var/lib/apt/lists/*

# aws-cli signs the R2 requests, since the bucket is private.
RUN set -eux; \
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip 2>/dev/null || \
    curl -fsSL "https://s3.amazonaws.com/aws-cli/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip; \
    unzip -q /tmp/awscliv2.zip -d /tmp; \
    /tmp/aws/install; \
    rm -rf /tmp/aws /tmp/awscliv2.zip

# One artifact per tarball, fetched as parallel ranges because a single stream
# is latency-bound on this uplink, then verified against the published sums.
COPY fetch-artifact.sh /usr/local/bin/fetch-artifact.sh
RUN chmod 0755 /usr/local/bin/fetch-artifact.sh

RUN --mount=type=secret,id=r2 \
    ARTIFACT_BASE=${ARTIFACT_BASE} PARTS=${PARTS} R2_BUCKET=${R2_BUCKET} \
    AWS_ACCESS_KEY_ID=$(cut -d: -f1 /run/secrets/r2) \
    AWS_SECRET_ACCESS_KEY=$(cut -d: -f2 /run/secrets/r2) \
    AWS_REGION=auto \
    sh -ec 'fetch-artifact.sh go.tgz /tmp/go.tgz; tar -C /usr/local -xzf /tmp/go.tgz; rm -f /tmp/go.tgz; rm -rf /usr/local/go/test /usr/local/go/doc'

RUN --mount=type=secret,id=r2 \
    ARTIFACT_BASE=${ARTIFACT_BASE} PARTS=${PARTS} R2_BUCKET=${R2_BUCKET} \
    AWS_ACCESS_KEY_ID=$(cut -d: -f1 /run/secrets/r2) \
    AWS_SECRET_ACCESS_KEY=$(cut -d: -f2 /run/secrets/r2) \
    AWS_REGION=auto \
    sh -ec 'fetch-artifact.sh node.tgz /tmp/node.tgz; tar -C /usr/local --strip-components=1 -xzf /tmp/node.tgz; rm -f /tmp/node.tgz'

RUN --mount=type=secret,id=r2 \
    ARTIFACT_BASE=${ARTIFACT_BASE} PARTS=${PARTS} R2_BUCKET=${R2_BUCKET} \
    AWS_ACCESS_KEY_ID=$(cut -d: -f1 /run/secrets/r2) \
    AWS_SECRET_ACCESS_KEY=$(cut -d: -f2 /run/secrets/r2) \
    AWS_REGION=auto \
    sh -ec 'fetch-artifact.sh gh.tgz /tmp/gh.tgz; tar -C /usr/local -xzf /tmp/gh.tgz; rm -f /tmp/gh.tgz'

RUN --mount=type=secret,id=r2 \
    ARTIFACT_BASE=${ARTIFACT_BASE} PARTS=${PARTS} R2_BUCKET=${R2_BUCKET} \
    AWS_ACCESS_KEY_ID=$(cut -d: -f1 /run/secrets/r2) \
    AWS_SECRET_ACCESS_KEY=$(cut -d: -f2 /run/secrets/r2) \
    AWS_REGION=auto \
    sh -ec 'fetch-artifact.sh kubectl.tgz /tmp/kubectl.tgz; tar -C /usr/local -xzf /tmp/kubectl.tgz; chmod 0755 /usr/local/bin/kubectl; rm -f /tmp/kubectl.tgz'

ENV PATH=/usr/local/go/bin:/usr/local/bin:$PATH

# Created and owned up front so no later layer needs a recursive chown.
RUN mkdir -p /home/runner/go /home/runner/.npm /home/runner/.cache /opt/hostedtoolcache \
    && chown -R runner:docker /home/runner/go /home/runner/.npm /home/runner/.cache /opt/hostedtoolcache

USER runner

COPY --chown=runner:docker go/grooszy/go.mod go/grooszy/go.sum /tmp/go-cache/grooszy/
COPY --chown=runner:docker go/chat/go.mod go/chat/go.sum /tmp/go-cache/chat/
COPY --chown=runner:docker go/fai/go.mod go/fai/go.sum /tmp/go-cache/fai/
RUN cd /tmp/go-cache/grooszy && go mod download \
    && cd /tmp/go-cache/chat && go mod download \
    && cd /tmp/go-cache/fai && go mod download \
    && rm -rf /tmp/go-cache
