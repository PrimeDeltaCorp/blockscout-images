#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
[ "$#" -gt 0 ] || { echo "usage: $0 <gitops explorer values.yaml>..." >&2; exit 2; }
status=0
for values in "$@"; do
  python3 -I - "$values" "$root/test/fixtures" <<'PY' || status=1
import difflib, sys, yaml
values, fixtures = sys.argv[1], sys.argv[2]
frontend = yaml.safe_load(open(values))["frontend"]
checks = [
    ("frontend-poststart-hook.sh", frontend["lifecycle"]["postStart"]["exec"]["command"][2]),
    ("frontend-footer-links.txt", frontend.get("env", {}).get("NEXT_PUBLIC_FOOTER_LINKS", "") + "\n"),
]
ok = True
for name, actual in checks:
    expected = open(f"{fixtures}/{name}").read()
    if actual != expected:
        ok = False
        sys.stdout.writelines(difflib.unified_diff(expected.splitlines(True), actual.splitlines(True), f"test/fixtures/{name}", values))
print(f"{values}: {'in sync' if ok else 'OUT OF SYNC'}")
sys.exit(0 if ok else 1)
PY
done
exit "$status"
