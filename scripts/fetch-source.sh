#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
source "$here/versions.env"

component=${1:?backend|frontend}
dest=${2:?destination directory}
case "$component" in
  backend)  repo=$BACKEND_REPO;  tag=$BACKEND_TAG;  commit=$BACKEND_COMMIT ;;
  frontend) repo=$FRONTEND_REPO; tag=$FRONTEND_TAG; commit=$FRONTEND_COMMIT ;;
  *) echo "unknown component: $component" >&2; exit 2 ;;
esac

[ -e "$dest" ] && { echo "$dest already exists" >&2; exit 1; }
git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$tag" "$repo" "$dest"
actual=$(git -C "$dest" rev-parse HEAD)
if [ "$actual" != "$commit" ]; then
  echo "tag $tag resolves to $actual, expected $commit" >&2
  exit 1
fi

for p in "$here/$component"/patches/*.patch; do
  git -C "$dest" apply --index "$p"
  echo "applied $(basename "$p")"
done
