#!/bin/bash
# Copies results.jsonl (and live-peak.json, if present) from the harness's App Group on the iPhone given as $1.
set -euo pipefail
cd "$(dirname "$0")"
device=${1:-Pulsar}
mkdir -p ../../build/spike355-results
for file in results.jsonl live-peak.json; do
  xcrun devicectl device copy from --device "$device" --domain-type appGroupDataContainer \
    --domain-identifier group.io.damao.inkflow.spike355 --source "$file" \
    --destination "../../build/spike355-results/$file" || true
done
ls -l ../../build/spike355-results
