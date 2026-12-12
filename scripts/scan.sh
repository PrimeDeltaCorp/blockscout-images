#!/usr/bin/env bash
set -euo pipefail
image=${1:?image reference}
out=${2:?output directory}
trivy_image=${TRIVY_IMAGE:-aquasec/trivy:0.76.1}
cache=${TRIVY_CACHE_DIR:-$HOME/.cache/trivy}
mkdir -p "$out" "$cache"
name=$(echo "$image" | tr '/:@' '___')

docker run --rm \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v "$cache":/root/.cache/trivy \
  -v "$(cd "$out" && pwd)":/out \
  "$trivy_image" image --quiet --scanners vuln --list-all-pkgs \
  --format json --output "/out/$name.json" "$image"

python3 -I - "$out/$name.json" <<'PY'
import json, sys, collections
d = json.load(open(sys.argv[1]))
sev = collections.Counter(); fixable = collections.Counter(); seen = set()
for r in d.get("Results", []):
    for v in r.get("Vulnerabilities") or []:
        key = (v["VulnerabilityID"], v["PkgName"], v.get("InstalledVersion"), v.get("PkgPath", r["Target"]))
        if key in seen:
            continue
        seen.add(key)
        sev[v["Severity"]] += 1
        if v.get("FixedVersion"):
            fixable[v["Severity"]] += 1
os_ = d.get("Metadata", {}).get("OS", {})
print(json.dumps({"image": d.get("ArtifactName"), "os": f'{os_.get("Family")} {os_.get("Name")}',
                  "CRITICAL": sev["CRITICAL"], "HIGH": sev["HIGH"], "MEDIUM": sev["MEDIUM"], "LOW": sev["LOW"],
                  "fixable_CRITICAL": fixable["CRITICAL"], "fixable_HIGH": fixable["HIGH"]}))
PY

if [ "${FAIL_ON_FIXABLE:-0}" = "1" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd)
  docker run --rm \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "$cache":/root/.cache/trivy \
    -v "$root/.trivyignore":/trivyignore:ro \
    "$trivy_image" image --quiet --skip-db-update --scanners vuln --ignorefile /trivyignore \
    --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 --format table "$image"
fi
