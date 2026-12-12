#!/usr/bin/env bash
set -euo pipefail
registry=${1:?ECR registry host}
archive=${2:?docker save archive of the image}

image=$(docker load -i "$archive" | sed -n 's/^Loaded image: //p' | tail -1)
[ -n "$image" ] || { echo "::error::no tagged image in $archive"; exit 1; }
repo=${image%%:*}
tag=${image##*:}

local_config=$(tar -xOf "$archive" manifest.json | python3 -I -c '
import json, re, sys
print("sha256:" + re.sub(r"^blobs/sha256/|\.json$", "", json.load(sys.stdin)[0]["Config"]))
')

manifest() {
  aws ecr batch-get-image --repository-name "$repo" --image-ids "$1" \
    --accepted-media-types application/vnd.oci.image.index.v1+json application/vnd.docker.distribution.manifest.list.v2+json \
    application/vnd.oci.image.manifest.v1+json application/vnd.docker.distribution.manifest.v2+json \
    --query 'images[0].imageManifest' --output text
}

remote_config() {
  local m
  m=$(manifest "imageTag=$tag")
  [ "$m" != "None" ] || return 0
  printf '%s' "$m" | python3 -I -c '
import json, sys
m = json.load(sys.stdin)
if "manifests" in m:
    amd64 = [x["digest"] for x in m["manifests"] if x.get("platform", {}).get("os") == "linux" and x.get("platform", {}).get("architecture") == "amd64"]
    print("index " + (amd64[0] if amd64 else ""))
else:
    print("config " + m["config"]["digest"])
' | {
    read -r kind value
    if [ "$kind" = index ] && [ -n "$value" ]; then
      manifest "imageDigest=$value" | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["config"]["digest"])'
    else
      echo "$value"
    fi
  }
}

existing=$(remote_config)
if [ -n "$existing" ]; then
  if [ "$existing" = "$local_config" ]; then
    echo "$repo:$tag is already in ECR with the same image config $local_config"
    exit 0
  fi
  echo "::error::$repo:$tag already exists in ECR with image config $existing, but this build is $local_config. ECR tags are immutable, so this build cannot be published as $tag. Bump BACKEND_PD_REVISION or FRONTEND_PD_REVISION in versions.env (pdN to pdN+1) and merge that change to publish it."
  exit 1
fi

docker tag "$image" "$registry/$repo:$tag"
docker push "$registry/$repo:$tag"
pushed=$(remote_config)
if [ "$pushed" != "$local_config" ]; then
  echo "::error::pushed $repo:$tag but ECR reports image config ${pushed:-none} instead of $local_config"
  exit 1
fi
digest=$(aws ecr describe-images --repository-name "$repo" --image-ids imageTag="$tag" \
  --query 'imageDetails[0].imageDigest' --output text)
echo "$registry/$repo:$tag@$digest (image config $local_config)"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  echo "$registry/$repo:$tag@$digest" >> "$GITHUB_STEP_SUMMARY"
fi
