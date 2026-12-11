#!/bin/bash
# Copies results.jsonl and live-peak.json from the harness's App Group on the iPhone named $1, plus the
# JetsamEvent and Keyboard crash reports, into build/spike355-results/.
set -euo pipefail
cd "$(dirname "$0")"
device=${1:-Pulsar}
out=../../build/spike355-results
mkdir -p "$out/crash"
for file in results.jsonl live-peak.json; do
  xcrun devicectl device copy from --device "$device" --domain-type appGroupDataContainer \
    --domain-identifier group.io.damao.inkflow.spike355 --source "$file" --destination "$out/$file" || true
done
listing=$(mktemp)
xcrun devicectl device info files --device "$device" --domain-type systemCrashLogs --json-output "$listing" >/dev/null
python3 -c '
import json, sys
def walk(node):
    if isinstance(node, dict):
        for value in node.values(): yield from walk(value)
        path = node.get("relativePath") or node.get("path") or node.get("name")
        if isinstance(path, str): yield path
    elif isinstance(node, list):
        for value in node: yield from walk(value)
names = sorted({p for p in walk(json.load(open(sys.argv[1]))) if ("JetsamEvent" in p or "Keyboard" in p) and p.endswith(".ips")})
print("\n".join(names))
' "$listing" | while read -r name; do
  xcrun devicectl device copy from --device "$device" --domain-type systemCrashLogs --source "$name" \
    --destination "$out/crash/$(basename "$name")" >/dev/null || true
done
rm -f "$listing"
ls -lR "$out"
