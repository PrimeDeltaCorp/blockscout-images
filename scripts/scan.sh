#!/usr/bin/env bash
set -euo pipefail
archive=${1:?docker save archive of the image}
out=${2:?output directory}
name=${3:-$(basename "$archive" .tar)}
trivy_image=${TRIVY_IMAGE:-aquasec/trivy:0.76.1@sha256:790fd66d1697395d8693d1acaa1ea702406a20f109b6fc7bac8db623eca6c06c}
cache=${TRIVY_CACHE_DIR:-$HOME/.cache/trivy}
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out" "$cache"
archive=$(cd "$(dirname "$archive")" && pwd)/$(basename "$archive")
out=$(cd "$out" && pwd)

trivy() {
  docker run --rm --user "$(id -u):$(id -g)" \
    -v "$(cd "$cache" && pwd)":/cache \
    -v "$archive":/scan/image.tar:ro \
    -v "$out":/out \
    -v "$root/.trivyignore":/scan/.trivyignore:ro \
    "$trivy_image" image --cache-dir /cache --quiet --scanners vuln --input /scan/image.tar "$@"
}

trivy --list-all-pkgs --format json --output "/out/$name.json"

python3 -I - "$out/$name.json" "$name" <<'PY'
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
print(json.dumps({"image": sys.argv[2], "os": f'{os_.get("Family")} {os_.get("Name")}',
                  "CRITICAL": sev["CRITICAL"], "HIGH": sev["HIGH"], "MEDIUM": sev["MEDIUM"], "LOW": sev["LOW"],
                  "fixable_CRITICAL": fixable["CRITICAL"], "fixable_HIGH": fixable["HIGH"]}))
PY

if [ "${FAIL_ON_FIXABLE:-0}" = "1" ]; then
  trivy --skip-db-update --ignorefile /scan/.trivyignore \
    --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 --format table
fi
