# Server image for the agentmemory and qmd components of
# helm/agent-mem-experiments.
#
# CI builds it for linux/amd64 and linux/arm64 and pushes it to
# gsoci.azurecr.io/giantswarm/agent-mem-experiments, tagged with the release
# version; the chart defaults agentmemory.image.tag to that appVersion.
#
# Contents: agentmemory from npm, the iii engine, and the iii `state` and `http`
# workers, all pinned and SHA-256 verified per TARGETARCH. Baking the workers
# in means the pod never downloads them from the iii worker registry.
#
# Also qmd (npm @tobilu/qmd) with git and ssh, for the qmd component. qmd runs
# with remote embeddings only, so the image carries no llama.cpp binaries or
# GGUF models: optional dependencies are left out, except the sqlite-vec
# extension of TARGETARCH, and node-llama-cpp's sources are removed.
#
# The qmd install runs with --ignore-scripts. The only scripts it skips are
# node-llama-cpp's postinstall, which would download or build llama.cpp, and
# node-gyp-build for the tree-sitter grammars. qmd parses code through
# web-tree-sitter and the grammars' .wasm files, never their native addons, and
# tree-sitter-javascript 0.23.1 and tree-sitter-typescript 0.23.2 ship an
# x86-64 binary as their linux-arm64 prebuild, so on arm64 node-gyp-build falls
# back to compiling, which needs Python and a compiler the image does not have.
# better-sqlite3 needs no script: it loads its prebuild at runtime. The build
# loads it with the sqlite-vec extension to check both are the right ones.
#
# Differences from upstream deploy/Dockerfile:
#   - no root entrypoint, gosu or chown: the image runs as UID 1000 and the
#     chart starts `iii compose` itself (start.sh in the runtime ConfigMap),
#     so it passes Pod Security Standards "restricted" with a read-only root
#     filesystem;
#   - installs the published npm package instead of building from source.
#
# Local build:
#   docker buildx build --platform linux/amd64,linux/arm64 .
#
# QMD_VERSION is independent; SQLITE_VEC_VERSION follows qmd's sqlite-vec
# dependency (optionalDependencies in its package.json).
#
# Bump all pins together, from the agentmemory release:
#   AGENTMEMORY_VERSION  package.json version
#   III_VERSION          package.json "iii-sdk", hashes in src/cli/engine-install.ts
#   STATE/HTTP hashes    COMPOSE_WORKER_VERSIONS in src/cli/compose-project.ts,
#                        hashes in the iii-hq/workers release notes of
#                        state/v<x> and http/v<x> (WORKERS_BUILD)

ARG AGENTMEMORY_VERSION=0.9.35
ARG QMD_VERSION=2.9.0
ARG SQLITE_VEC_VERSION=0.1.9
ARG III_VERSION=0.25.1
ARG WORKERS_BUILD=a8ed4889f54cb34cb9ffdb6e44190484d90ba950

# Downloads and checks only, so it runs on the build platform without emulation.
FROM --platform=$BUILDPLATFORM node:26-bookworm-slim AS fetch
ARG TARGETARCH
ARG III_VERSION
ARG WORKERS_BUILD
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /fetch
RUN set -eu; \
  case "${TARGETARCH:-amd64}" in \
    amd64) T=x86_64-unknown-linux-gnu; \
      III_SHA=0f486f0fb175013fdebd482735228a47de5fd5014d375a9720cb4f958341208a; \
      STATE_SHA=dcbe2dbf51809be455361421625fc3f07995c5ec6103e8de42bf41830b51e61d; \
      HTTP_SHA=f7959f90392338251e9a087b2bc004d9a53204ec7b08e9d913f8e29f0efb4569 ;; \
    arm64) T=aarch64-unknown-linux-gnu; \
      III_SHA=5938c6d2f25df8e301c058ef0bcfc9f858840c8b77d3eff1fa1bc83f67bd136c; \
      STATE_SHA=11327ae5ced04139b328afb972c3c6762540143300c48052eecab615ae28f1d3; \
      HTTP_SHA=b6ef2dce652e3a5618b5ad709bcbf5219f10f62970c76701e592bb96ededdac4 ;; \
    *) echo "unsupported TARGETARCH ${TARGETARCH}" >&2; exit 1 ;; \
  esac; \
  W="https://github.com/iii-hq/workers/releases/download/build-${WORKERS_BUILD}"; \
  curl -fsSL -o iii.tgz "https://github.com/iii-hq/iii/releases/download/iii/v${III_VERSION}/iii-${T}.tar.gz"; \
  curl -fsSL -o state.tgz "${W}/state-${T}.tar.gz"; \
  curl -fsSL -o http.tgz "${W}/http-${T}.tar.gz"; \
  printf '%s  iii.tgz\n%s  state.tgz\n%s  http.tgz\n' "$III_SHA" "$STATE_SHA" "$HTTP_SHA" | sha256sum -c -; \
  mkdir -p bin workers; \
  tar xzf iii.tgz -C bin; tar xzf state.tgz -C workers; tar xzf http.tgz -C workers; \
  chmod 0755 bin/iii workers/state workers/http

FROM node:26-bookworm-slim
ARG AGENTMEMORY_VERSION
ARG III_VERSION
ARG QMD_VERSION
ARG SQLITE_VEC_VERSION
ARG TARGETARCH

# git and ssh for qmd's KB sync.
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates git openssh-client \
 && rm -rf /var/lib/apt/lists/*

COPY --from=fetch /fetch/bin/iii /usr/local/bin/iii
COPY --from=fetch /fetch/workers/ /opt/iii-workers/
RUN iii --version 2>&1 | grep -qF "${III_VERSION}" \
 || { echo "iii binary is not ${III_VERSION}" >&2; exit 1; }

WORKDIR /opt/agentmemory
RUN printf '{"name":"agentmemory-image","version":"1.0.0","private":true}\n' > package.json \
 && npm install "@agentmemory/agentmemory@${AGENTMEMORY_VERSION}" --omit=optional --no-fund --no-audit \
 && npm cache clean --force \
 && test "$(node -p "require('./node_modules/iii-sdk/package.json').version")" = "${III_VERSION}"

WORKDIR /opt/qmd
RUN set -eu; \
  case "${TARGETARCH:-amd64}" in amd64) A=x64 ;; arm64) A=arm64 ;; *) echo "unsupported TARGETARCH ${TARGETARCH}" >&2; exit 1 ;; esac; \
  printf '{"name":"qmd-image","version":"1.0.0","private":true}\n' > package.json; \
  npm install "@tobilu/qmd@${QMD_VERSION}" "sqlite-vec-linux-${A}@${SQLITE_VEC_VERSION}" --omit=optional --ignore-scripts --no-fund --no-audit; \
  rm -rf node_modules/node-llama-cpp/llama; \
  npm cache clean --force; \
  test "$(node -p "require('./node_modules/@tobilu/qmd/package.json').version")" = "${QMD_VERSION}"; \
  node -e "const D=require('better-sqlite3'); const db=new D(':memory:'); require('sqlite-vec').load(db); db.prepare('select vec_version()').get()"; \
  ln -s /opt/qmd/node_modules/.bin/qmd /usr/local/bin/qmd

ENV AGENTMEMORY_DATA_DIR=/data \
    HOME=/home/node \
    III_TELEMETRY_ENABLED=false \
    MALLOC_ARENA_MAX=2

USER 1000:1000
EXPOSE 3111
# The chart overrides the command with its start.sh; this is for ad-hoc runs.
ENTRYPOINT ["/opt/agentmemory/node_modules/.bin/agentmemory"]
