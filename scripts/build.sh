#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
source "$here/versions.env"

component=${1:?backend|frontend}
src=${2:?source directory}
shift 2
pd_sha=$(git -C "$here" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)
created=$(date -u +%Y-%m-%dT%H:%M:%SZ)

case "$component" in
  backend)
    tag="${BACKEND_RELEASE_VERSION}-${BACKEND_PD_REVISION}"
    image="${IMAGE_PREFIX:-}${BACKEND_IMAGE}:${tag}"
    docker buildx build "$@" \
      --file "$src/docker/Dockerfile" \
      --build-arg BASE_IMAGE="$BACKEND_BASE_IMAGE" \
      --build-arg RELEASE_VERSION="$BACKEND_RELEASE_VERSION" \
      --build-arg BLOCKSCOUT_VERSION="v$BACKEND_RELEASE_VERSION" \
      --label org.opencontainers.image.title=blockscout \
      --label org.opencontainers.image.version="$tag" \
      --label org.opencontainers.image.licenses=GPL-3.0 \
      --label org.opencontainers.image.created="$created" \
      --label org.opencontainers.image.source="$BACKEND_REPO" \
      --label org.opencontainers.image.revision="$BACKEND_COMMIT" \
      --label io.primedelta.build.revision="$pd_sha" \
      --tag "$image" "$src"
    ;;
  frontend)
    tag="${FRONTEND_TAG}-${FRONTEND_PD_REVISION}"
    image="${IMAGE_PREFIX:-}${FRONTEND_IMAGE}:${tag}"
    docker buildx build "$@" \
      --file "$src/Dockerfile" \
      --build-arg BASE_IMAGE="$FRONTEND_BASE_IMAGE" \
      --build-arg GIT_COMMIT_SHA="${FRONTEND_COMMIT:0:8}" \
      --build-arg GIT_TAG="$FRONTEND_TAG" \
      --label org.opencontainers.image.title=frontend \
      --label org.opencontainers.image.version="$tag" \
      --label org.opencontainers.image.licenses=GPL-3.0 \
      --label org.opencontainers.image.created="$created" \
      --label org.opencontainers.image.source="$FRONTEND_REPO" \
      --label org.opencontainers.image.revision="$FRONTEND_COMMIT" \
      --label io.primedelta.build.revision="$pd_sha" \
      --tag "$image" "$src"
    ;;
  *) echo "unknown component: $component" >&2; exit 2 ;;
esac
echo "$image"
